module Lockstep.Kernel.InventoryTest
  ( tests
  ) where

import Data.Foldable (for_)
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

import Lockstep.Kernel.Inventory
  ( EntryKind (..)
  , FolderInventory (..)
  , InventoryEntry (..)
  , LeftOut (..)
  , approves
  , descends
  , entryKindFromText
  , entryKindText
  , excludeLines
  , leftOut
  , maxFileBytes
  )

file :: String -> Integer -> InventoryEntry
file path bytes =
  InventoryEntry (T.pack path) PlainFile bytes False

folder :: String -> Bool -> InventoryEntry
folder path =
  InventoryEntry (T.pack path) Folder 0

reasonOf :: InventoryEntry -> Maybe LeftOut
reasonOf =
  leftOut

sample :: FolderInventory
sample =
  FolderInventory
    [ file ".env" 10
    , file "README.md" 20
    , folder "node_modules" False
    , folder "src" False
    , file "src/app.py" 30
    , file "weird name[1].txt" 5
    ]
    True

tests :: TestTree
tests =
  testGroup
    "Lockstep.Kernel.Inventory"
    [ testCase "likely secrets are left out, anywhere in the folder" $ do
        for_ [".env", ".env.local", "config/.npmrc", "keys/id_rsa", "id_ed25519.pub", "tls/server.pem", "deploy.key", ".aws/credentials", "infra/prod.tfvars", "secrets.json"] $ \p ->
          reasonOf (file p 1) @?= Just LikelySecret
    , testCase "generated content, large files, other repositories and special files are left out" $ do
        reasonOf (folder "node_modules" False) @?= Just Generated
        reasonOf (file "web/node_modules/x/index.js" 1) @?= Just Generated
        reasonOf (file ".DS_Store" 1) @?= Just Generated
        reasonOf (file "data.bin" (maxFileBytes + 1)) @?= Just TooLarge
        reasonOf (folder "vendor/lib" True) @?= Just NestedRepository
        reasonOf (InventoryEntry (T.pack "pipe") Special 0 False) @?= Just NotAFile
    , testCase "ordinary files are kept" $
        for_ ["README.md", "src/main.py", "environment.md", "keyboard.txt", "docs/secrets-policy.md"] $ \p ->
          reasonOf (file p 100) @?= Nothing
    , testCase "the walk does not look into folders left out whole" $ do
        assertBool "node_modules" (not (descends (T.pack "node_modules")))
        assertBool ".ssh" (not (descends (T.pack ".SSH")))
        assertBool "src" (descends (T.pack "src"))
    , testCase "exclude lines are anchored, escaped, and keep Lockstep's starting directory out" $ do
        let
          odd' = FolderInventory [file "a b/#x*.key" 1, folder "node_modules" False] True
        excludeLines odd' @?= fmap T.pack ["/.lockstep-start-*", "/a\\ b/\\#x\\*.key", "/node_modules/"]
    , testCase "approval needs the same complete inventory and only its included files" $ do
        let
          staged = fmap T.pack ["README.md", "src/app.py", "weird name[1].txt"]
        assertBool "as reviewed" (approves sample sample staged)
        assertBool "fewer files (the folder's .gitignore)" (approves sample sample (fmap T.pack ["README.md"]))
        assertBool "a left-out file staged" (not (approves sample sample (fmap T.pack [".env"])))
        assertBool "a folder path staged as a file" (not (approves sample sample (fmap T.pack ["src"])))
        assertBool "an unknown file staged" (not (approves sample sample (fmap T.pack ["other.txt"])))
        assertBool "the folder changed" (not (approves sample sample {inventoryEntries = file "new.txt" 1 : inventoryEntries sample} staged))
        assertBool "an incomplete review" (not (approves sample {inventoryComplete = False} sample {inventoryComplete = False} staged))
    , testCase "entry kinds read back" $
        for_ [minBound .. maxBound] $
          \kind -> entryKindFromText (entryKindText kind) @?= Right kind
    ]
