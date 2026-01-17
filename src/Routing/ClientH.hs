{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE DeriveAnyClass #-}

module Routing.ClientH where

import Control.Monad.Except (throwError)
import Control.Monad.IO.Class (liftIO)
import qualified Control.Monad.Reader as Gm

import qualified Data.ByteString.Lazy as Lbs
import Data.Maybe (fromMaybe)
import Data.UUID (UUID)
import qualified Data.UUID as Uu
import Data.ByteString (ByteString)
import Data.Text (Text, unpack, pack)

import GHC.Generics (Generic)

import qualified Data.Aeson as Ae

import Servant.API.Generic
import Servant.API (JSON, PlainText, ReqBody, Get, Post, Delete, OctetStream, (:>), Capture, NoContent, Header, Raw, addHeader, Headers)
import Servant.Auth.Server (Auth, JWT, BasicAuth, AuthResult (..))
import Servant.Server.Generic (AsServerT, genericServerT)

import Api.Types (ClientInfo, AIServerApp, ApiError (..), AppEnv (..), fakeClientInfo, Html (..), SessionItems (..))
import qualified DB.Opers as DbB
import qualified Assets.Storage as DbA
import qualified Api.RequestTypes as Rq
import qualified Api.ResponseTypes as Rr
import qualified Routing.ClientR as Cr
import qualified Api.Session as Sess


-- Anonymous Handlers:
publicHandlers :: ToServant Cr.PublicRoutes (AsServerT AIServerApp)
publicHandlers = genericServerT $ Cr.PublicRoutes {
    loginPR = loginHandler
    , helpPR = helpHandler
    -- , homePage = homePageHandler
  }


loginHandler :: Rq.LoginForm -> AIServerApp Rr.LoginResult
loginHandler form = do
  liftIO $ putStrLn $ "@[loginHandler] user:" <> unpack form.username <> ", pwd: "
      <> unpack form.secret
  -- TODO: check for u/p validity, if so return new Session, otherwise throw error:
  Sess.loginUser form


helpHandler :: Maybe Text -> AIServerApp Html
helpHandler mbFilter = do
  liftIO $ putStrLn $ "@[helpHandler] filter: " <> show mbFilter
  pure . Html $ "<html><head><title>HELP!</title></head><body>HELP</body></html>"


fromAuthResult :: AuthResult a -> AIServerApp a
fromAuthResult (Authenticated uid) = return uid
fromAuthResult x =
  throwError UnauthorizedAE
    -- . DT.pack . show $ x


privateHandlers :: AuthResult ClientInfo -> ToServant Cr.PrivateRoutes (AsServerT AIServerApp)
privateHandlers authResult = genericServerT $ Cr.PrivateRoutes {
    client = clientHandlers authResult
  , asset = assetHandlers authResult
  , file = fileHandlers authResult
  , storage = storageHandlers authResult
  }


--- Client:

clientHandlers :: AuthResult ClientInfo -> ToServant Cr.ClientRoutes (AsServerT AIServerApp)
clientHandlers authResult = genericServerT $ Cr.ClientRoutes {
  getClient = getClientHandler authResult
  , updatePassword = updatePasswordHandler authResult
  , updatePreferences = updatePreferencesHandler authResult
  }


getClientHandler :: AuthResult ClientInfo -> UUID -> AIServerApp ClientInfo
getClientHandler authResult clientId =
  liftIO fakeClientInfo


updatePasswordHandler authResult updatePassword = do
  liftIO $ putStrLn $ "@[updatePasswordHandler] updatePassword: " <> show updatePassword
  pure $ Rr.ReplyClientRequest "OK"


updatePreferencesHandler :: AuthResult ClientInfo -> Rq.UpdatePreferences -> AIServerApp Rr.ReplyClientRequest
updatePreferencesHandler authResult updatePreferences = do
  liftIO $ putStrLn $ "@[updatePreferencesHandler] updatePreferences: " <> show updatePreferences
  pure $ Rr.ReplyClientRequest "OK"



-- Assets:
assetHandlers :: AuthResult ClientInfo -> ToServant Cr.AssetRoutes (AsServerT AIServerApp)
assetHandlers authResult = genericServerT $ Cr.AssetRoutes {
    getAsset = getAssetHandler authResult
  }

getAssetHandler :: AuthResult ClientInfo -> UUID -> Maybe Text -> AIServerApp (Headers '[Header "Content-Type" Text] ByteString)
getAssetHandler authResult assetId mbP = do
  appEnv <- Gm.ask
  case appEnv.s3Storage_Ctxt of
    Nothing -> do
      liftIO $ putStrLn "@[getAssetHandler] s3Storage_Ctxt is not set"
      throwError . InternalErrorAE $ pack "@[getAssetHandler] s3Storage_Ctxt is not set"
    Just s3Conn -> do
      rezA <- liftIO $ DbA.getAsset appEnv.pgPool_Ctxt s3Conn assetId
      case rezA of
        Left err -> do
          liftIO $ putStrLn $ "@[getAssetHandler] getAsset err: " <> err
          throwError . InternalErrorAE $ pack err
        Right (contentType, assetData) -> do
          liftIO $ putStrLn $ "@[getAssetHandler] assetId: " <> show assetId <> " p: " <> show mbP
          pure $ addHeader contentType (Lbs.toStrict assetData)


-- Files:
fileHandlers :: AuthResult ClientInfo -> ToServant Cr.FileRoutes (AsServerT AIServerApp)
fileHandlers authResult = genericServerT $ Cr.FileRoutes {
    getFile = getFileHandler authResult
  }

getFileHandler :: AuthResult ClientInfo -> [Text] -> AIServerApp (Headers '[Header "Content-Type" Text] ByteString)
getFileHandler authResult filePath = do
  appEnv <- Gm.ask
  case appEnv.s3Storage_Ctxt of
    Nothing -> do
      liftIO $ putStrLn "@[getFileHandler] s3Storage_Ctxt is not set"
      throwError . InternalErrorAE $ pack "@[getFileHandler] s3Storage_Ctxt is not set"
    Just s3Conn -> do
      rezA <- liftIO $ DbA.getFile s3Conn filePath
      case rezA of
        Left err -> do
          liftIO $ putStrLn $ "@[getFileHandler] getFile err: " <> err
          throwError . InternalErrorAE $ pack err
        Right (contentType, fileData) -> do
          liftIO $ putStrLn $ "@[getFileHandler] filePath: " <> show filePath 
          pure $ addHeader contentType (Lbs.toStrict fileData)


-- Storage:
storageHandlers :: AuthResult ClientInfo -> ToServant Cr.StorageRoutes (AsServerT AIServerApp)
storageHandlers authResult = genericServerT $ Cr.StorageRoutes {
    storagePut = storagePutHandler authResult
  , storageGet = storageGetHandler authResult
  , storageDel = storageDelHandler authResult
  }

storagePutHandler :: AuthResult ClientInfo -> Rq.StoragePut -> AIServerApp Rr.ReplyClientRequest
storagePutHandler authResult storagePut = do
  liftIO $ putStrLn $ "@[storagePutHandler] storagePut: " <> show storagePut 
  pure $ Rr.ReplyClientRequest "OK"

storageGetHandler :: AuthResult ClientInfo -> UUID -> AIServerApp ByteString
storageGetHandler authResult itemId = do
  liftIO $ putStrLn $ "@[storageGetHandler] itemId: " <> show itemId 
  pure "OK"

storageDelHandler :: AuthResult ClientInfo -> UUID -> AIServerApp Rr.ReplyClientRequest
storageDelHandler authResult itemId = do
  liftIO $ putStrLn $ "@[storageDelHandler] itemId: " <> show itemId 
  pure $ Rr.ReplyClientRequest "OK"
