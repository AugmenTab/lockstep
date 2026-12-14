module Lockstep.Data.CloneSourceTest
  ( tests
  ) where

import Data.Foldable (for_)
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

import Lockstep.Data.CloneSource (cloneSourceFromText, cloneSourceToText)

accepted :: String -> Bool
accepted =
  isRight . cloneSourceFromText . T.pack

tests :: TestTree
tests =
  testGroup
    "Lockstep.Data.CloneSource"
    [ testCase "a public repository's HTTPS address is kept as given, trimmed" $ do
        fmap cloneSourceToText (cloneSourceFromText (T.pack "  https://github.com/owner/project.git ")) @?= Right (T.pack "https://github.com/owner/project.git")
        assertBool "without .git" (accepted "https://gitlab.com/group/sub/project")
        assertBool "upper-case host" (accepted "https://GitHub.com/owner/project")
    , testCase "other transports are refused" $
        for_ ["http://github.com/o/p.git", "ssh://git@github.com/o/p.git", "git@github.com:o/p.git", "git://github.com/o/p.git", "file:///srv/repo", "ext::sh -c touch% /tmp/x", "fd::3"] $ \a ->
          assertBool a (not (accepted a))
    , testCase "credentials, ports, queries and fragments are refused" $
        for_ ["https://user:token@github.com/o/p.git", "https://token@github.com/o/p.git", "https://github.com:8443/o/p.git", "https://github.com/o/p.git?x=1", "https://github.com/o/p.git#main"] $ \a ->
          assertBool a (not (accepted a))
    , testCase "this computer, IP addresses and private names are refused" $
        for_ ["https://localhost/o/p.git", "https://127.0.0.1/o/p.git", "https://[::1]/o/p.git", "https://10.0.0.5/o/p.git", "https://git/o/p.git", "https://host.docker.internal/o/p.git", "https://nas.local/o/p.git", "https://git.lan/o/p.git", "https://-bad.com/o/p.git"] $ \a ->
          assertBool a (not (accepted a))
    , testCase "an address must name a repository, plainly" $
        for_ ["", "   ", "https://github.com", "https://github.com/", "https://github.com/o/../p.git", "https://github.com/o/p .git", "https://github.com/o/p\233.git", "not a url"] $ \a ->
          assertBool a (not (accepted a))
    ]
