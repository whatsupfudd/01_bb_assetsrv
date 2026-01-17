{-# LANGUAGE DataKinds           #-}
{-# LANGUAGE TypeOperators       #-}
{-# LANGUAGE DeriveGeneric       #-}
{-# LANGUAGE FlexibleContexts    #-}

module Routing.ClientR where

import Data.ByteString (ByteString)
import Data.Text (Text)
import Data.UUID (UUID)

import GHC.Generics (Generic)

import Servant.API.Generic
import Servant.API (JSON, PlainText, ReqBody, Get, Post, Delete, OctetStream
          , (:>), Capture, QueryParam,QueryParam', Optional, Raw, Header, Headers, CaptureAll)
import Servant.Auth.Server (Auth, JWT, BasicAuth)

import Api.Types (ClientInfo, Html)
import qualified Api.RequestTypes as Rq
import qualified Api.ResponseTypes as Rr



data PublicRoutes route = PublicRoutes {
    loginPR :: route :- "login" :> ReqBody '[JSON] Rq.LoginForm :> Post '[JSON] Rr.LoginResult
  , helpPR :: route :- "help" :> QueryParam' '[Optional] "needle" Text :> Get '[PlainText] Html
  }
  deriving (Generic)


data PrivateRoutes route = PrivateRoutes {
  client :: route :- "client" :> ToServantApi ClientRoutes
  , asset :: route :- "asset" :> ToServantApi AssetRoutes
  , file :: route :- "file" :> ToServantApi FileRoutes
  , storage :: route :- "storage" :> ToServantApi StorageRoutes
  }
  deriving (Generic)


data ClientRoutes route = ClientRoutes {
      getClient :: route :- Capture "clientId" UUID :> Get '[JSON] ClientInfo
    , updatePassword :: route :- ReqBody '[JSON] Rq.UpdatePassword :> Post '[JSON] Rr.ReplyClientRequest
    , updatePreferences :: route :- ReqBody '[JSON] Rq.UpdatePreferences :> Post '[JSON] Rr.ReplyClientRequest
  }
  deriving (Generic)


newtype AssetRoutes route = AssetRoutes {
  getAsset :: route :-  Capture "assetId" UUID :> QueryParam' '[Optional] "p" Text :> Get '[OctetStream] (Headers '[Header "Content-Type" Text] ByteString)
  }
  deriving (Generic)

newtype FileRoutes route = FileRoutes {
  getFile :: route :-  CaptureAll "filePath" Text :> Get '[OctetStream] (Headers '[Header "Content-Type" Text] ByteString)
  }
  deriving (Generic)


data StorageRoutes route = StorageRoutes {
    storagePut :: route :- ReqBody '[JSON] Rq.StoragePut :> Post '[JSON] Rr.ReplyClientRequest
  , storageGet :: route :- Capture "itemId" UUID :> Get '[OctetStream] ByteString
  , storageDel :: route :- Capture "itemId" UUID :> Delete '[JSON] Rr.ReplyClientRequest
  }
  deriving (Generic)
