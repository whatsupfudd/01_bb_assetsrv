{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric  #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE DataKinds      #-}

module Api.RequestTypes where

import Data.Text (Text)
import Data.UUID (UUID)
import Data.Time.Clock (UTCTime)

import GHC.Generics (Generic)

import Data.Aeson (FromJSON, ToJSON, Value)

import Servant.API (NoContent)


data LoginForm = LoginForm {
    username :: Text
    , secret :: Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)


newtype LoginRequest = SimpleLR LoginForm


-- | 2. Client management
data UpdatePassword = UpdatePassword { 
    username :: Text
  , oldSecret :: Text
  , newSecret :: Text
  } deriving (Show, Eq, Generic, FromJSON, ToJSON)


newtype UpdatePreferences = UpdatePreferences { 
    preferences :: Value
  } deriving (Show, Eq, Generic, FromJSON, ToJSON)


-- | 5. Storage
data StoragePut = StoragePut { 
    name :: Text
  , mimeType :: Text
  } deriving (Show, Eq, Generic, FromJSON, ToJSON)

data StorageMeta = StorageMeta { 
    itemId :: UUID
  , location :: Text
  , created :: UTCTime
  } deriving (Show, Eq, Generic, FromJSON, ToJSON)

