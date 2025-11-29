{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE DataKinds #-}
{-# OPTIONS_GHC -Wno-partial-fields #-}

module Api.ResponseTypes where

import Data.Int (Int32, Int64)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.UUID (UUID)
import Data.UUID.V4 (nextRandom)
import Data.Time.Clock (UTCTime (..), getCurrentTime)

import GHC.Generics (Generic)

import qualified Data.Aeson as Ae

import Api.Types (SessionItems)


data LoginResult =
  ErrorLR String
  | UnauthorizedLR String
  | AuthenticatedLR SessionItems
  deriving stock Generic
  deriving anyclass (Ae.ToJSON)


newtype ReplyClientRequest = ReplyClientRequest {
    tmpResult :: Text -- Lbs.ByteString
  }
  deriving stock Generic
  deriving anyclass Ae.ToJSON


data AssetRV = AssetRV {
    notes :: Maybe Text
  , size :: Maybe Int64
  , assetEId :: UUID
  }
  deriving (Show, Eq, Generic, Ae.ToJSON)