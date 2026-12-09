{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Monad (unless)
import Assets.AdminDelivery (adminDelivery, assess, previewMime)
import Network.HTTP.Types (status200,status404)
import Network.Wai (defaultRequest,pathInfo,responseLBS)
import qualified Network.Wai.Test as W

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label) >> putStrLn ("PASS: "++label)
main :: IO ()
main = do
  check "unique enabled row" (assess True (1,Just "image/png",42,1)==Right 42)
  check "shared UUID refused" (assess False (1,Nothing,42,2)==Left "ambiguous_key")
  check "inactive inspect allowed" (assess False (2,Nothing,42,1)==Right 42)
  check "inactive delivery refused" (assess True (2,Nothing,42,1)==Left "inactive")
  check "negative size refused" (assess True (1,Nothing,-1,1)==Left "invalid_size")
  check "preview exact MIME whitelist" (previewMime (Just "IMAGE/PNG")==Just "image/png" && previewMime (Just "image/svg+xml")==Nothing && previewMime (Just "text/html")==Nothing)
  let next _ respond = respond (responseLBS status200 [] "legacy")
      disabled = adminDelivery False (error "unexpected DB/S3 access") next
      enabled = adminDelivery True (error "unexpected DB/S3 access") next
      path = ["aisadm","asset","2ef0b968-6bc0-48a3-b716-18953931dadc","1","info"]
      requestAt p app = W.runSession (W.request (defaultRequest {pathInfo=p})) app
  r <- requestAt path disabled
  check "route disabled by default" (W.simpleStatus r==status404)
  legacy <- requestAt ["asset","example"] enabled
  check "legacy paths delegated unchanged" (W.simpleStatus legacy==status200 && W.simpleBody legacy=="legacy")
  bad <- requestAt ["aisadm","asset","not-uuid","1","info"] enabled
  check "malformed route denied without DB" (W.simpleStatus bad==status404)
  invalid <- requestAt ["aisadm","asset","2ef0b968-6bc0-48a3-b716-18953931dadc","01","download"] enabled
  check "noncanonical UID denied without DB" (W.simpleStatus invalid==status404)
