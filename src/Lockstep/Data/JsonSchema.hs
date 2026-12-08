{-# LANGUAGE RoleAnnotations #-}
{-# LANGUAGE TypeFamilies #-}

{- | A Fleece interpreter that renders a schema as a JSON Schema document.

A role's answer has one Fleece schema: "Fleece.Aeson" decodes the answer with
it, and this interpreter gives the same schema to the provider as the shape
the answer must take (the CLI's @--json-schema@), so the two cannot disagree.
Objects are closed (@additionalProperties: false@) unless the schema has
additional fields; a schema's description becomes the document's.
-}
module Lockstep.Data.JsonSchema
  ( JsonSchema
  , jsonSchema
  ) where

import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Kind (Type)
import Data.Maybe (fromMaybe)
import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Fleece.Core qualified as FC
import Flipstone.Prelude
import GHC.TypeLits (symbolVal)

type JsonSchema :: Type -> Type
type role JsonSchema phantom
newtype JsonSchema a
  = JsonSchema [(T.Text, Aeson.Value)]

-- | The document of a schema.
jsonSchema :: FC.Schema JsonSchema a -> Aeson.Value
jsonSchema schema =
  let
    JsonSchema properties = FC.schemaInterpreter schema
    described =
      maybe [] (\d -> [(T.pack "description", Aeson.String (NET.toText d))]) (FC.schemaDescription schema)
  in
    jsonObject (properties <> described)

jsonObject :: [(T.Text, Aeson.Value)] -> Aeson.Value
jsonObject =
  Aeson.object . fmap (\(k, v) -> (Key.fromText k, v))

typed :: String -> JsonSchema a
typed name =
  JsonSchema [(T.pack "type", Aeson.String (T.pack name))]

-- | A schema used inside another, with its description.
nested :: FC.Schema JsonSchema a -> Aeson.Value
nested =
  jsonSchema

data Property
  = Property
  { propertyName :: T.Text
  , propertySchema :: Aeson.Value
  , propertyRequired :: Bool
  }

instance FC.Fleece JsonSchema where
  newtype Object JsonSchema _ _
    = ObjectSchema ([Property], Maybe Aeson.Value)
  newtype Field JsonSchema _ _
    = FieldSchema Property
  newtype AdditionalFields JsonSchema _ _
    = AdditionalSchema Aeson.Value
  newtype UnionMembers JsonSchema _ _
    = UnionSchema [Aeson.Value]
  newtype TaggedUnionMembers JsonSchema _ _
    = TaggedSchema [(T.Text, [Property])]

  interpretFormat format schema =
    let
      JsonSchema properties = FC.schemaInterpreter schema
    in
      JsonSchema (properties <> [(T.pack "format", Aeson.String (T.pack format))])
  interpretNumber _ = typed "number"
  interpretText _ = typed "string"
  interpretBoolean _ = typed "boolean"
  interpretArray _ items =
    JsonSchema [(T.pack "type", Aeson.String (T.pack "array")), (T.pack "items", nested items)]
  interpretNull _ = typed "null"
  interpretNullable _ schema =
    JsonSchema [(T.pack "anyOf", Aeson.toJSON [nested schema, jsonObject [(T.pack "type", Aeson.String (T.pack "null"))]])]
  required name _ schema =
    FieldSchema (Property (T.pack name) (nested schema) True)
  optional name _ schema =
    FieldSchema (Property (T.pack name) (nested schema) False)
  mapField _ (FieldSchema property) =
    FieldSchema property
  additionalFields _ schema =
    AdditionalSchema (nested schema)
  interpretObjectNamed _ (ObjectSchema (properties, additional)) =
    JsonSchema (objectProperties properties additional)
  constructor _ =
    ObjectSchema ([], Nothing)
  field (ObjectSchema (properties, additional)) (FieldSchema property) =
    ObjectSchema (properties <> [property], additional)
  additional (ObjectSchema (properties, _)) (AdditionalSchema schema) =
    ObjectSchema (properties, Just schema)
  interpretValidateNamed _ _ _ schema =
    JsonSchema (unwrap schema)
  interpretValidateAnonymous _ _ schema =
    JsonSchema (unwrap schema)
  interpretBoundedEnumNamed _ toText =
    JsonSchema
      [ (T.pack "type", Aeson.String (T.pack "string"))
      , (T.pack "enum", Aeson.toJSON (fmap toText [minBound .. maxBound]))
      ]
  interpretUnionNamed _ (UnionSchema members) =
    JsonSchema [(T.pack "anyOf", Aeson.toJSON members)]
  unionMemberWithIndex _ schema =
    UnionSchema [nested schema]
  unionCombine (UnionSchema left) (UnionSchema right) =
    UnionSchema (left <> right)
  interpretTaggedUnionNamed _ tagName (TaggedSchema members) =
    let
      tagged (tag, properties) =
        jsonObject (objectProperties (Property (T.pack tagName) (jsonObject [(T.pack "const", Aeson.String tag)]) True : properties) Nothing)
    in
      JsonSchema [(T.pack "anyOf", Aeson.toJSON (fmap tagged members))]
  taggedUnionMemberWithTag proxy (ObjectSchema (properties, _)) =
    TaggedSchema [(T.pack (symbolVal proxy), properties)]
  taggedUnionCombine (TaggedSchema left) (TaggedSchema right) =
    TaggedSchema (left <> right)
  interpretJsonString schema =
    JsonSchema (unwrap schema)

unwrap :: FC.Schema JsonSchema a -> [(T.Text, Aeson.Value)]
unwrap schema =
  let
    JsonSchema properties = FC.schemaInterpreter schema
  in
    maybe properties (\d -> properties <> [(T.pack "description", Aeson.String (NET.toText d))]) (FC.schemaDescription schema)

objectProperties :: [Property] -> Maybe Aeson.Value -> [(T.Text, Aeson.Value)]
objectProperties properties additional =
  [ (T.pack "type", Aeson.String (T.pack "object"))
  , (T.pack "properties", jsonObject [(propertyName p, propertySchema p) | p <- properties])
  , (T.pack "required", Aeson.toJSON [propertyName p | p <- properties, propertyRequired p])
  , (T.pack "additionalProperties", fromMaybe (Aeson.Bool False) additional)
  ]
