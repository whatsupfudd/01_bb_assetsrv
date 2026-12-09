{-# LANGUAGE QuasiQuotes #-}
{-# LANGUAGE OverloadedStrings #-}
-- Narrow, opt-in development HTTP adapter. All object-store configuration and
-- operations remain in AssetSrv. No changes to the existing Servant routes.
module Assets.AdminDelivery (adminDelivery, previewMime, assess) where

import Data.Aeson (object, (.=), encode)
import qualified Data.ByteString.Lazy as L
import qualified Data.ByteString.Char8 as B
import Data.Int (Int32, Int64)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.UUID as U
import qualified Hasql.Pool as P
import qualified Hasql.Session as S
import qualified Hasql.TH as TH
import Hasql.Statement (Statement)
import Network.HTTP.Types
import Network.Wai
import qualified Network.Minio as Mn
import System.Timeout (timeout)
import Text.Read (readMaybe)
import UnliftIO.Exception (tryAny)
import Api.Types (AppEnv(..))
import Assets.Types (S3Conn(..))
import qualified Assets.S3Ops as Ops

-- Explicit UID + UUID, no ambiguous historical metadata version resolution.
-- COUNT includes all records, including disabled and retired ones.
lookupStmt :: Statement (Int32,U.UUID) (Maybe (Int32,Maybe Text,Int64,Int64))
lookupStmt = [TH.maybeStatement|
  select
    a.status::int4, a.contentType::text?, a.size::int8,
    (select count(*) from asset b where b.eid=a.eid)::int8
  from asset a
  where a.uid=$1::int4 and a.eid=$2::uuid
 |]

previewMime :: Maybe Text -> Maybe Text
previewMime mt = do
  t <- T.toLower . T.strip <$> mt
  if t `elem` ["image/png","image/jpeg","image/gif","image/webp","image/avif",
                "audio/mpeg","audio/mp3","audio/wav","audio/x-wav","audio/ogg","audio/mp4","audio/flac",
                "video/mp4","video/webm","video/ogg"] then Just t else Nothing

-- Policy is checked again for every HTTP request, including downloads.
-- A check may inspect an inactive record; content may not be delivered.
assess :: Bool -> (Int32,Maybe Text,Int64,Int64) -> Either Text Int64
assess opening (status,_,size,aliases)
  | aliases /= 1 = Left "ambiguous_key"
  | opening && status /= 1 = Left "inactive"
  | size < 0 = Left "invalid_size"
  | otherwise = Right size

-- Current AssetSrv buffers GET results. Keep a conservative development limit
-- on recorded/observed object size; this is not a concurrent memory quota.
maxContentBytes :: Int64
maxContentBytes = 128 * 1024 * 1024

-- A distinct route prefix avoids altering the behaviour of existing clients.
-- Only deploy with explicit enablement on an isolated, trusted dev instance.
adminDelivery :: Bool -> AppEnv -> Middleware
adminDelivery enabled env next req respond = case pathInfo req of
  "aisadm":_ ->
    if not enabled then respond (plain status404 "not found")
    else case pathInfo req of
      ["aisadm","asset",eidText,uidText,mode]
        | requestMethod req == methodGet
        , Just eid <- U.fromText eidText
        , U.toText eid == eidText
        , Just uid <- readMaybe (T.unpack uidText) :: Maybe Int32
        , uid > 0, T.pack (show uid)==uidText
        , mode `elem` ["info","preview","download"] -> do
            -- Return only controlled errors; never expose SDK/config internals.
            result <- tryAny $ timeout (120*1000000) $ handle env uid eid mode
            respond $ case result of
              Right (Just r) -> r
              _ -> plain status503 "AssetSrv operation failed or timed out"
      _ -> respond (plain status404 "not found")
  _ -> next req respond

commonHeaders :: ResponseHeaders
commonHeaders = [("Cache-Control","no-store"),("X-Content-Type-Options","nosniff")]

plain :: Status -> L.ByteString -> Response
plain code body = responseLBS code (("Content-Type","text/plain; charset=utf-8"):commonHeaders) body

handle :: AppEnv -> Int32 -> U.UUID -> Text -> IO Response
handle env uid eid mode = do
  let opening = mode /= "info"
      info state mime bytes = responseLBS status200 (("Content-Type","application/json"):commonHeaders) $ encode $ object
        ["assetUid" .= T.pack (show uid),"assetId" .= U.toText eid,"state" .= (state::Text),
         "mediaType" .= (mime::Maybe Text),"objectBytes" .= fmap (T.pack . show) (bytes::Maybe Int64)]
      rejected state mime bytes = if opening then plain status409 (L.fromStrict (TE.encodeUtf8 state)) else info state mime bytes
  row <- P.use (pgPool_Ctxt env) (S.statement (uid,eid) lookupStmt)
  case row of
    Left _ -> pure (plain status503 "asset metadata unavailable")
    Right Nothing -> pure (plain status404 "asset record not found")
    Right (Just meta@(_,mime,_,_)) -> case assess opening meta of
      Left state -> pure (rejected state mime Nothing)
      Right expected -> case s3Storage_Ctxt env of
        Nothing -> pure (rejected "not_configured" mime Nothing)
        Just conn -> do
          let key = U.toText eid
          stat <- Mn.runMinio (connInfoCn conn) (Mn.statObject (bucketCn conn) key Mn.defaultGetObjectOptions)
          case stat of
            Left _ -> pure (rejected "storage_unavailable" mime Nothing)
            Right obj -> do
              let actual = Mn.oiSize obj
              if actual /= expected || actual < 0 then pure (rejected "size_mismatch" mime (Just actual))
              else if actual > maxContentBytes then pure (rejected "size_limit" mime (Just actual))
              else if not opening then pure (info "size_match" mime (Just actual))
              else case (mode,previewMime mime) of
                ("preview",Nothing) -> pure (plain status415 "unsupported preview type")
                _ -> do
                  fetched <- Ops.getStream conn key
                  case fetched of
                    Left _ -> pure (plain status503 "asset content unavailable")
                    Right body
                      | L.length body /= expected -> pure (plain status409 "asset size changed during retrieval")
                      | otherwise -> do
                          -- Recheck the metadata after the buffered retrieval.
                          -- Does not create an atomic cross-store snapshot.
                          fresh <- P.use (pgPool_Ctxt env) (S.statement (uid,eid) lookupStmt)
                          case fresh of
                            Right (Just current) | current==meta -> do
                              let mimeHeader = if mode=="preview" then maybe "application/octet-stream" TE.encodeUtf8 (previewMime mime) else "application/octet-stream"
                                  disposition = if mode=="preview" then "inline" else "attachment; filename=\"" <> TE.encodeUtf8 key <> "\""
                              pure (responseLBS status200 ([("Content-Type",mimeHeader),("Content-Disposition",disposition),("Content-Length",B.pack (show expected))]++commonHeaders) body)
                            _ -> pure (plain status409 "asset metadata changed during retrieval")
