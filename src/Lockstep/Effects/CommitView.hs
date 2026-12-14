{-# LANGUAGE OverloadedStrings #-}

{- | The conversation's view of a project's code (R4): one commit's files, read
by Lockstep itself from the repository's Git objects, never from a working
tree or a VM. The Engineer's @read@, @list@ and @search@ calls in a
conversation are answered here, in the same form the development VM answers
them ("runtime/vm/guest-exec"), so the same bridge carries them. Nothing here
can write: every command is Git plumbing that reads objects ('protectedGit').

Reading is authorized as writing is, without a write grant: every call asks,
before it reads and again before it answers, whether the repository is still
the one authorized ('viewAuthorized': the folder's authorization, its setup,
and the very Git directory confirmed for it), and once it is not, nothing more
is read or answered and the call says why. A saved commit id authorizes
nothing by itself. Git reads the commit's own objects: replacement refs
(@git replace@) are never followed ('Lockstep.Effects.GitSupervisor.git').
-}
module Lockstep.Effects.CommitView
  ( CommitView (..)
  , viewTool
  , viewPath
  ) where

import Data.Aeson ((.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as AK
import Data.Aeson.Types qualified as AT
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.IO (FilePath)
import Text.Show (show)

import Lockstep.Effects.GitSupervisor (protectedGit, protectedGitExit)
import Lockstep.Kernel.GitBasis (CommitId, commitIdText)

-- | A repository, the commit the conversation sees of it, and whether it may still be read.
data CommitView
  = CommitView
  { viewRepository :: FilePath
  , viewCommit :: CommitId
  , viewAuthorized :: IO (Either T.Text ())
  -- ^ asked before every read and before its answer: why the repository may no longer be read, if so
  }

-- | The most text one call answers with.
outputLimit :: Int
outputLimit =
  262144

{- | A path the model gave, relative to the repository root: leading @/@,
@./@ and the VM's workspace prefix are dropped (the Engineer is told the
same paths as in its VM); @..@ and empty segments are refused.
-}
viewPath :: T.Text -> Either T.Text T.Text
viewPath raw =
  let
    trimmed = T.dropWhile (== '/') (fromMaybe raw (T.stripPrefix (T.pack "/workspace") raw))
    segments = L.filter (\s -> s /= T.pack "." && not (T.null s)) (T.splitOn (T.pack "/") trimmed)
  in
    if T.pack ".." `L.elem` segments || T.any (== '\0') raw
      then Left (T.pack "Paths are relative to the repository root and cannot use '..'.")
      else Right (T.intercalate (T.pack "/") segments)

{- | Answers one tool call (its request as the bridge wrote it) with the
body the VM would give: @{"v":1,"seq":n,"status":"ok","stdout":…,"truncated":…}@,
or @"failed"@ with a detail. Any other operation is refused.
-}
viewTool :: CommitView -> T.Text -> BS.ByteString -> IO BS.ByteString
viewTool view op request =
  case Aeson.eitherDecodeStrict request >>= AT.parseEither parseRequest of
    Left _ -> pure (encode (refused Nothing (T.pack "malformed-request")))
    Right (sequenceNumber, requestOp, args)
      | requestOp /= op -> pure (encode (refused (Just sequenceNumber) (T.pack "op-mismatch")))
      | otherwise -> do
          authorized <- viewAuthorized view
          read' <- either (pure . Left) (const (operate view op args)) authorized
          {- Asked again once it is read: what a repository put in its place while
          Git read it gave is never answered with. -}
          still <- either (pure . Left) (const (viewAuthorized view)) authorized
          let
            answer = still >> read'
          pure . encode $ case answer of
            Left detail -> statusOf sequenceNumber (T.pack "failed") ["detail" .= detail]
            Right (out, cut) -> statusOf sequenceNumber (T.pack "ok") ["stdout" .= out, "truncated" .= cut]
 where
  parseRequest =
    Aeson.withObject "request" $ \o ->
      (,,)
        <$> o .: "seq"
        <*> o .: "op"
        <*> (fromMaybe (Aeson.Object mempty) <$> o .:? "args")
  encode =
    LBS.toStrict . Aeson.encode
  statusOf :: Int -> T.Text -> [AT.Pair] -> Aeson.Value
  statusOf sequenceNumber status rest =
    Aeson.object (["v" .= (1 :: Int), "seq" .= sequenceNumber, "status" .= status] <> rest)
  refused :: Maybe Int -> T.Text -> Aeson.Value
  refused sequenceNumber detail =
    Aeson.object ["v" .= (1 :: Int), "seq" .= sequenceNumber, "status" .= T.pack "refused", "detail" .= detail]

operate :: CommitView -> T.Text -> Aeson.Value -> IO (Either T.Text (T.Text, Bool))
operate view op args =
  case T.unpack op of
    "read" -> withPath readFile'
    "list" -> withPath listDirectory'
    "search" ->
      case textArg "pattern" of
        Just wanted | not (T.null wanted) -> withPath (search wanted)
        _ -> pure (Left (T.pack "ValueError: bad pattern"))
    _ -> pure (Left (T.pack "This conversation's tools only read the project's files."))
 where
  repo = viewRepository view
  commit = T.unpack (commitIdText (viewCommit view))
  textArg :: AK.Key -> Maybe T.Text
  textArg key = AT.parseMaybe (Aeson.withObject "args" (.: key)) args
  intArg :: AK.Key -> Maybe Int
  intArg key = AT.parseMaybe (Aeson.withObject "args" (.: key)) args
  withPath action =
    either (pure . Left) action (viewPath (fromMaybe T.empty (textArg "path")))
  cut text =
    if T.length text > outputLimit then (T.take outputLimit text, True) else (text, False)
  decoded =
    TE.decodeUtf8With lenientDecode
  readFile' path
    | T.null path = pure (Left (T.pack "IsADirectoryError: the repository root is a directory; list it instead"))
    | otherwise = do
        blob <- protectedGit repo ["cat-file", "blob", commit <> ":" <> T.unpack path]
        pure $ case blob of
          Left _ -> Left (T.pack "FileNotFoundError: no file " <> path <> T.pack " at this commit")
          Right bytes ->
            let
              start = max 1 (fromMaybe 1 (intArg "offset"))
              count = max 1 (fromMaybe 2000 (intArg "limit"))
              chosen = L.take count (L.drop (start - 1) (T.lines (decoded (BS.take (4 * outputLimit) bytes))))
              numbered = T.concat [T.justifyRight 6 ' ' (T.pack (show n)) <> T.pack "\t" <> line <> T.pack "\n" | (n, line) <- L.zip [start :: Int ..] chosen]
            in
              Right (cut numbered)
  listDirectory' path = do
    let
      target = if T.null path then commit else commit <> ":" <> T.unpack path
    listing <- protectedGit repo ["ls-tree", "-z", target]
    pure $ case listing of
      Left _ -> Left (T.pack "FileNotFoundError: no directory " <> path <> T.pack " at this commit")
      Right bytes ->
        Right . cut . T.intercalate (T.pack "\n") $
          [ kindOf meta <> T.pack " " <> name
          | entry <- L.filter (not . BS.null) (BS.split 0 bytes)
          , let
              (meta, rest) = T.breakOn (T.pack "\t") (decoded entry)
              name = T.drop 1 rest
          ]
  kindOf meta =
    case T.words meta of
      [mode, kind, _]
        | kind == T.pack "tree" -> T.pack "dir"
        | mode == T.pack "120000" -> T.pack "link"
      _ -> T.pack "file"
  search wanted path = do
    found <-
      protectedGitExit repo $
        ["grep", "-nIE", "--no-color", "-e", T.unpack wanted, commit, "--"] <> [T.unpack path | not (T.null path)]
    pure $ case found of
      Left code -> Left (T.pack "search failed: " <> code)
      Right (code, out, err)
        | code == 0 -> Right (cut (T.unlines (fmap (stripCommit . decoded) (L.filter (not . BS.null) (BS.split 10 out)))))
        | code == 1 -> Right (T.empty, False)
        | otherwise -> Left (T.pack "search failed: " <> T.take 400 (decoded err))
  -- git grep names the commit before each path: "<commit>:path:line:text".
  stripCommit line =
    fromMaybe line (T.stripPrefix (T.pack commit <> T.pack ":") line)
