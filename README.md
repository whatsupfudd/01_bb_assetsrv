# assetsrv

**Authorised asset storage and delivery service for BeeBod and the FUDD
ecosystem.**

`assetsrv` is a Haskell HTTP service that provides controlled access to
binary assets stored in an S3-compatible object store.

Its current implementation combines:

- PostgreSQL-backed account and session information;
- JWT authentication;
- PostgreSQL asset metadata;
- S3/MinIO-compatible binary storage;
- Servant HTTP routing;
- Warp HTTP serving;
- CORS policy handling; and
- direct asset and object retrieval.

At its simplest, the current service provides the following flow:

```text
client
  |
  | login
  v
assetsrv
  |
  +------> PostgreSQL
  |          accounts
  |          authentication
  |          sessions
  |          asset metadata
  |
  `------> S3-compatible object store
               asset bytes
```

Within the wider BeeBod/FUDD architecture, `assetsrv` is intended to become
the **authorisation and delivery-control boundary** for private assets.

The long-term architecture separates this control-plane responsibility from
high-volume byte delivery:

```text
application / EasyWordy
          |
          v
       assetsrv
  identity / ACL / grants
  manifests / audit / keys
          |
          v
       CDN / edge
   authorised delivery
          |
          v
 private object storage
```

That CDN-oriented architecture is a **roadmap direction**.

The current repository still proxies asset bytes directly from the configured
S3-compatible store.

The current package version is:

```text
0.1.0.0
```

---

## Contents

- [Role in BeeBod and FUDD](#role-in-beebod-and-fudd)
- [Responsibilities](#responsibilities)
- [Current implementation status](#current-implementation-status)
- [Architecture](#architecture)
- [Asset model](#asset-model)
- [Storage model](#storage-model)
- [Authentication and sessions](#authentication-and-sessions)
- [HTTP API](#http-api)
- [Getting started](#getting-started)
- [Configuration](#configuration)
- [Running the server](#running-the-server)
- [S3-compatible storage](#s3-compatible-storage)
- [PostgreSQL requirements](#postgresql-requirements)
- [Asset retrieval](#asset-retrieval)
- [Library-level storage operations](#library-level-storage-operations)
- [Error handling](#error-handling)
- [CORS](#cors)
- [Graceful shutdown](#graceful-shutdown)
- [Module map](#module-map)
- [Security status](#security-status)
- [Production delivery architecture](#production-delivery-architecture)
- [Relationship with assetmgr](#relationship-with-assetmgr)
- [Development roadmap](#development-roadmap)
- [Testing strategy](#testing-strategy)
- [Design principles](#design-principles)
- [Known limitations](#known-limitations)
- [Repository housekeeping](#repository-housekeeping)
- [License](#license)

---

# Role in BeeBod and FUDD

FUDD applications produce and consume many forms of binary data:

```text
images
audio
video
documents
generated media
application resources
intermediate artifacts
published assets
```

Storing those objects directly in PostgreSQL is generally undesirable.

Instead, FUDD uses a split model:

```text
PostgreSQL                    Object storage
-----------                   --------------
identity                      bytes
metadata                      large payloads
relationships                 immutable objects
ownership
status
provenance
```

`assetsrv` provides the HTTP boundary in front of that object storage.

Conceptually:

```text
                 +----------------------+
                 |    FUDD client       |
                 +----------+-----------+
                            |
                            | authenticated request
                            v
                 +----------------------+
                 |       assetsrv       |
                 |                      |
                 | identity             |
                 | authorisation        |
                 | metadata lookup      |
                 | delivery control     |
                 +----+------------+----+
                      |            |
                      v            v
               PostgreSQL       S3 store
                metadata         bytes
```

This means client applications do not need:

- S3 credentials;
- direct access to storage buckets;
- knowledge of physical object-store configuration; or
- storage-provider-specific APIs.

The service can instead expose stable asset identities.

---

# Responsibilities

The intended responsibility of `assetsrv` is narrow:

> **determine whether an asset may be accessed and provide a controlled
> mechanism through which the asset can be delivered.**

That includes or will eventually include:

```text
asset identity
authentication
access control
asset metadata
delivery authorization
content metadata
cache policy
audit information
delivery grants
```

It should not gradually become the owner of every asset-management task.

Operational activities such as:

```text
bulk ingest
filesystem reconciliation
object-store replication
CDN synchronization
asset repair
publication reconciliation
```

belong in management tooling such as `assetmgr`.

---

# Current implementation status

The repository contains a functioning application skeleton with several real
subsystems, but it is still a development-stage service.

| Area | Status |
| --- | --- |
| Warp HTTP server | Implemented |
| Servant route definitions | Implemented |
| YAML configuration | Implemented |
| PostgreSQL pool | Implemented |
| Account lookup | Implemented |
| Password/secret lookup | Implemented, but requires hardening |
| JWT generation | Implemented |
| JWT signature validation | Implemented |
| S3-compatible connection | Implemented |
| Asset metadata lookup | Implemented |
| S3 asset retrieval | Implemented |
| Generic S3 object retrieval | Implemented |
| HTTP asset delivery | Implemented |
| HTTP object upload | Not connected to public API |
| Asset upload helpers | Library-level implementation exists |
| Storage PUT/GET/DELETE routes | Placeholder |
| Client-management routes | Placeholder |
| Per-asset ACL enforcement | Not implemented |
| Session cancellation enforcement | Not wired into request path |
| Range requests | Not implemented |
| Conditional GET / ETag | Not implemented |
| Streaming response to HTTP client | Not implemented |
| CDN delivery | Roadmap |
| Signed delivery grants | Roadmap |
| Manifest API | Roadmap |
| Audit trail | Roadmap |
| Automated test suite | Not implemented |

This distinction is important when evaluating the current API.

A declared route is not necessarily a completed production feature.

---

# Architecture

The current execution architecture is:

```text
CLI
 |
 v
configuration merge
 |
 +-- CLI
 +-- YAML
 `-- environment
 |
 v
RunOptions
 |
 v
server command
 |
 +------> PostgreSQL pool
 |
 v
Warp
 |
 v
Servant
 |
 +------> public routes
 |
 `------> JWT/Cookie-authenticated route tree
             |
             +------> PostgreSQL
             |
             `------> S3-compatible storage
```

At request time the application environment contains:

```haskell
AppEnv
```

with:

```text
runtime configuration
JWT settings
PostgreSQL pool
optional S3 connection
```

Handlers execute in a `ReaderT AppEnv` layered over an application error
monad.

This keeps long-lived service resources out of individual route functions.

---

# Asset model

The current in-memory asset representation is:

```haskell
data Asset = Asset
  { name        :: Maybe Text
  , uid         :: Maybe Int32
  , eid         :: UUID
  , description :: Maybe Text
  , contentType :: Text
  , size        :: Int64
  , version     :: Int32
  , notes       :: Maybe Text
  }
```

Two identities are distinguished:

```text
uid
    internal PostgreSQL integer identity

eid
    externally meaningful UUID
```

The object-store key used by current asset operations is derived from the
asset UUID:

```text
<asset-eid>
```

For example:

```text
2ef0b968-6bc0-48a3-b716-18953931dadc
```

This is a useful property because storage location does not have to expose a
database row number.

---

## Metadata versus content

Asset metadata resides in PostgreSQL:

```text
name
eid
description
content type
size
version
notes
```

while the binary object resides in S3-compatible storage.

Retrieval therefore performs two operations:

```text
asset UUID
    |
    +----> PostgreSQL
    |       find metadata / MIME type
    |
    `----> object store
            fetch UUID-keyed object
```

The service combines those results into one HTTP response.

---

# Storage model

`assetsrv` currently supports an S3-compatible object store through
`minio-hs`.

The configured storage context contains:

```haskell
data S3Config = S3Config
  { user   :: Text
  , passwd :: Text
  , host   :: Text
  , region :: Text
  , bucket :: Text
  }
```

This makes the implementation usable with MinIO and other sufficiently
compatible S3 services.

The S3 connection is created once during server setup and made available to
request handlers.

---

## Current object-key conventions

Two access modes currently exist.

### Asset mode

For an asset UUID:

```text
/asset/<uuid>
```

the S3 key is:

```text
<uuid>
```

and metadata is first loaded from PostgreSQL.

### File mode

For:

```text
/file/path/to/object
```

the S3 key becomes:

```text
path/to/object
```

without an asset metadata lookup.

The latter is useful for low-level object access during development, but
should not become a substitute for a proper asset authorization model.

---

# Authentication and sessions

The current authentication implementation uses:

```text
PostgreSQL
+
JWT
+
Servant Auth
```

---

## Login

A client submits:

```json
{
  "username": "alice",
  "secret": "..."
}
```

to:

```text
POST /login
```

The current login sequence is:

```text
credentials
    |
    v
account + authentication lookup
    |
    v
ClientInfo
    |
    v
JWT generation
    |
    v
cconnection row
    |
    v
LoginResult
```

A successful result contains:

```text
client information
connection ID
JWT
```

---

## Client identity

The JWT payload uses:

```haskell
data ClientInfo = ClientInfo
  { uid    :: Int32
  , eid    :: UUID
  , expiry :: UTCTime
  }
```

This represents the authenticated account identity as seen by the API.

---

## Connection records

A successful login currently inserts a record into:

```text
cconnection
```

containing:

```text
account identity
JWT token
```

The database layer also contains logic for detecting a connection cancelled
through:

```text
ccancel
```

but this cancellation check is **not currently connected to normal request
authorization**.

That needs to be corrected before session revocation can be considered an
implemented security feature.

---

# HTTP API

The route definitions distinguish:

```text
public routes
authenticated routes
```

The tables below describe the **declared current API**, not necessarily
production-complete behaviour.

---

## Public routes

### `POST /login`

Authenticate a user and obtain session/JWT information.

Request:

```json
{
  "username": "alice",
  "secret": "..."
}
```

Possible result categories are:

```text
Authenticated
Unauthorized
Error
```

---

### `GET /help`

Optional query:

```text
?needle=<text>
```

The current implementation returns placeholder HTML.

---

# Authenticated route tree

The Servant API declares the following routes behind:

```haskell
Auth '[JWT, Cookie] ClientInfo
```

However, see [Security status](#security-status): the current handlers do not
yet consistently reject unsuccessful `AuthResult` values.

---

## Client

### `GET /client/<client-id>`

Intended to obtain information about a client.

The current handler returns generated placeholder client information rather
than database-backed client details.

---

### `POST /client`

Two current route definitions occupy this same method/path combination:

```text
update password
update preferences
```

Both handlers are placeholders.

These should be separated into unambiguous paths before the client API is
treated as stable.

A likely future shape would distinguish concepts such as:

```text
/client/password
/client/preferences
```

but the current route contract should be corrected before becoming a public
API commitment.

---

## Asset

### `GET /asset/<asset-id>`

Optional query:

```text
?p=<text>
```

The parameter is currently logged but otherwise unused.

The handler:

1. resolves the asset metadata from PostgreSQL;
2. loads the UUID-keyed object from S3;
3. obtains the asset content type from the database; and
4. sends the object bytes with a `Content-Type` response header.

Conceptually:

```text
GET /asset/<eid>
       |
       v
PostgreSQL Asset
       |
       +--> contentType
       |
       v
S3 key = <eid>
       |
       v
HTTP response
```

---

## File

### `GET /file/<path...>`

Fetch an S3 object directly by path.

For example:

```text
GET /file/images/example.jpg
```

maps to:

```text
images/example.jpg
```

in the configured bucket.

The current implementation returns:

```text
Content-Type: image/jpeg
```

for every file regardless of its real MIME type.

This route should therefore currently be considered a development utility.

---

## Storage

The API declares:

```text
POST   /storage
GET    /storage/<uuid>
DELETE /storage/<uuid>
```

but all three current handlers are placeholders.

They do not yet implement persistent storage operations.

---

# Getting started

## Requirements

The current Stack configuration uses:

```text
Stackage snapshot: LTS 22.44
system-ghc:        true
```

Important dependencies include:

```text
Servant
servant-server
servant-auth-server
Warp
WAI
Hasql
Hasql.TH
Hasql Pool
minio-hs
JOSE
Aeson
YAML
Conduit
```

You will also need:

```text
PostgreSQL
an S3-compatible object store
```

for the primary server functionality.

---

## Local `minio-hs` dependency

The current `stack.yaml` contains:

```yaml
extra-deps:
  - ../../../../Haskell/Minio/minio-hs
```

so a standalone clone of the repository is **not currently self-contained**.

Either reproduce the FUDD development workspace layout or update
`stack.yaml` to use the intended `minio-hs` source.

This should eventually be replaced with a reproducible package or Git
dependency.

---

## Clone

```bash
git clone git@github.com:whatsupfudd/01_bb_assetsrv.git
cd 01_bb_assetsrv
```

---

## Build

```bash
stack build
```

---

## Show CLI help

```bash
stack exec -- assetsrv --help
```

The current commands are:

```text
help
version
server
```

---

## Version

```bash
stack exec -- assetsrv version
```

The version command reports both the package version and Git revision
information.

---

# Configuration

The default configuration path is:

```text
~/.fudd/assetsrv/config.yaml
```

It can be overridden using:

```text
--config
-c
```

or:

```text
assetsrvCONF
```

The application home can be changed using:

```text
assetsrvHOME
```

and otherwise defaults to:

```text
~/.fudd/assetsrv
```

---

## Example configuration

A development configuration can look like:

```yaml
debug: 1

server:
  host: "127.0.0.1"
  port: 8885

pgDb:
  host: "127.0.0.1"
  port: 5432
  user: "assetsrv"
  passwd: "development-password"
  dbase: "beebod"
  poolSize: 5
  poolTimeOut: 60

jwt:
  jEnabled: true
  keyFile: "$ASSETSRV_KEYS/assetsrv-jwk.json"

cors:
  oEnabled: true
  allowed:
    - "http://localhost:8080"

s3store:
  accessKey: "development-access-key"
  secretKey: "development-secret-key"
  host: "http://127.0.0.1:3900"
  region: "local"
  bucket: "beebod-assets"
```

The exact database name and storage values depend on the deployment.

---

## Configuration merging

Runtime options are assembled from:

```text
defaults
   +
YAML
   +
environment
   +
CLI
```

where implemented.

Current environment configuration includes:

```text
assetsrvHOME
assetsrvCONF
```

Environment-variable expansion is also implemented for the JWT key-file
path when it begins with `$`.

For example:

```yaml
jwt:
  keyFile: "$ASSETSRV_KEYS/assetsrv-jwk.json"
```

---

## Important configuration limitations

Several configuration fields exist ahead of their implementation.

For example:

```text
server.cache
pgDb.poolSize
pgDb.poolTimeOut
```

are represented in configuration structures, but are not all currently
propagated into effective runtime behaviour.

Configuration should therefore be checked against `Options.mergeOptions`
before assuming a field has an operational effect.

---

# Running the server

Start `assetsrv` with:

```bash
stack exec -- assetsrv server
```

The server startup process is:

```text
load configuration
       |
       v
acquire PostgreSQL pool
       |
       v
load/generate JWT key
       |
       v
initialize optional S3 connection
       |
       v
construct Servant application
       |
       v
apply logger + optional CORS
       |
       v
start Warp
```

The current runtime defaults to port:

```text
8885
```

but production and development deployments should normally specify the bind
host and port explicitly.

---

# S3-compatible storage

The low-level storage module provides several useful operations.

---

## Upload

Available library-level functions include:

```haskell
putStream
putFromText
putFile
```

These can upload:

```text
Conduit streams
ByteString content
local files
```

to an object key.

---

## Download

Available operations include:

```haskell
getFile
getFileB
getStream
```

---

## Listing

The S3 layer also supports:

```haskell
listFiles
listFilesWith
```

for object discovery.

Object listing should generally remain a management/diagnostic operation
rather than a request-time authorization mechanism.

Access policy should be based on canonical asset metadata and explicit
authorization decisions instead.

---

## HTTP-to-S3 transfer

The storage layer includes:

```haskell
streamHttpResponseToS3
```

which can consume a successful HTTP response and stream its body directly
into S3-compatible storage.

This is useful when an upstream service produces an asset accessible through
HTTP.

The current flow avoids first writing the complete upstream object to a
temporary local file.

---

# PostgreSQL requirements

The repository does not currently contain a complete migration or schema
definition.

It assumes several existing application tables.

---

## Authentication tables

The current login code expects concepts represented by:

```text
account
authentication
```

and joins them approximately as:

```text
account
  uid
  eid
  name

authentication
  account_fk
  method
  secret
```

The current query treats:

```text
method = 1
```

as the relevant authentication method.

---

## Connection/session tables

Session-related code expects:

```text
cconnection
ccancel
```

for active connection records and cancellation information.

---

## Asset table

`Assets.Storage` documents the intended asset metadata shape approximately
as:

```sql
CREATE TABLE asset (
  uid          serial PRIMARY KEY,
  eid          uuid NOT NULL,
  created_at   timestamp NOT NULL DEFAULT now(),
  status       int NOT NULL DEFAULT 1,
  name         text,
  description  text,
  contentType  varchar(255),
  size         bigint NOT NULL,
  version      int NOT NULL DEFAULT 1,
  notes        text
);
```

This SQL is currently source-code documentation, not a repository-managed
migration.

A proper provisioned schema should become part of the BeeBod deployment or
database-migration system.

---

# Asset retrieval

The principal implemented server operation is asset retrieval.

Given:

```text
GET /asset/<uuid>
```

the service performs:

```text
1. query PostgreSQL for asset metadata
2. obtain content type
3. derive S3 key from UUID
4. retrieve S3 object
5. return bytes with Content-Type
```

The database query currently requests:

```text
content type
name
description
size
notes
```

although only the content type is needed for the HTTP response.

---

## Current buffering behaviour

The current S3 retrieval pipeline eventually collects the complete object
into a lazy `ByteString`.

The HTTP handler then converts it to a strict `ByteString`.

Consequently, the current request path is effectively:

```text
S3
 |
 v
complete object in server memory
 |
 v
strict ByteString
 |
 v
HTTP response
```

This is acceptable for early development and small assets.

It is not the desired delivery path for large media files.

A production implementation should avoid buffering entire videos, large
audio files, archives, or other large objects in application memory.

---

# Library-level storage operations

`Assets.Storage` contains operations that are more advanced than the
currently exposed HTTP write API.

---

## `prepareNewAsset`

Constructs initial metadata for a new asset.

Defaults currently include:

```text
size    = 0
version = 1
```

---

## `insertNewAsset`

This path:

1. streams an upstream HTTP response to S3;
2. measures the resulting object;
3. inserts asset metadata into PostgreSQL; and
4. returns the populated `Asset`.

Conceptually:

```text
upstream HTTP
     |
     v
S3
     |
     v
size
     |
     v
PostgreSQL asset metadata
```

---

## `insertNewAssetFromB64`

A second helper accepts Base64 text, decodes it, stores the result in S3, and
inserts its metadata into PostgreSQL.

This currently materializes the decoded content in memory.

---

## Consistency caveat

Object storage and PostgreSQL are independent systems.

The present write sequence stores the object first and metadata second.

If the PostgreSQL operation fails after a successful S3 upload, an orphaned
object can remain.

A production asset-management workflow therefore needs:

```text
reconciliation
idempotency
retry policy
orphan detection
audit
```

rather than assuming the two systems provide one distributed transaction.

---

# Error handling

Handlers run through:

```haskell
AIServerApp
```

which is currently:

```text
ReaderT AppEnv
  over
ExceptT ApiError IO
```

`ApiError` distinguishes:

```text
DoesNotExist
InternalError
Unauthorized
UnknownSituation
```

and maps those to appropriate Servant responses such as:

```text
404
500
401
```

The error model is a useful start but should become more structured as the
public API stabilizes.

Storage failures, authorization failures, malformed identifiers, and
metadata inconsistencies should eventually remain distinguishable to
operators without leaking internal implementation detail to clients.

---

# CORS

CORS handling is implemented as WAI middleware.

The current policy supports:

```text
configured allowed origins
public route prefixes
OPTIONS requests
Authorization header
Content-Type header
DELETE
credentials
optional max-age
```

Default development origins include localhost.

Production deployments should always supply explicit allowed origins rather
than relying on development defaults.

---

# Graceful shutdown

Warp is configured with handlers for:

```text
SIGTERM
SIGINT
```

and a graceful-shutdown timeout.

This permits the service to stop accepting work and close its listening
socket when terminated by an operating-system or orchestration signal.

The PostgreSQL pool is acquired through a bracketed lifetime and released
when server execution ends.

---

# Module map

## Application

| Module | Responsibility |
| --- | --- |
| `MainLogic` | Runtime configuration and command dispatch |
| `Commands` | Command aggregation |
| `Commands.Server` | PostgreSQL + Warp/Servant startup |
| `Commands.Version` | Version and Git revision |
| `Commands.Help` | Current help placeholder |

---

## Configuration

| Module | Responsibility |
| --- | --- |
| `Options.Cli` | CLI parser |
| `Options.ConfFile` | YAML configuration structures |
| `Options.Runtime` | Effective runtime configuration |
| `Options` | CLI/file/environment configuration merge |

---

## HTTP/API

| Module | Responsibility |
| --- | --- |
| `Api.Types` | Client identity, application environment, API errors |
| `Api.RequestTypes` | JSON request structures |
| `Api.ResponseTypes` | JSON response structures |
| `Api.Session` | Login/JWT/session support |
| `Api.Serve` | Servant application assembly |
| `Api.Handlers` | Warp setup |
| `Routing.TopDefs` | Public/authenticated route split |
| `Routing.TopHandlers` | Top-level handlers |
| `Routing.ClientR` | Client/asset/file/storage route definitions |
| `Routing.ClientH` | Route implementations |

---

## Assets

| Module | Responsibility |
| --- | --- |
| `Assets.Types` | Asset and S3 configuration types |
| `Assets.S3Ops` | Low-level S3 operations |
| `Assets.Storage` | PostgreSQL metadata + S3 object operations |

---

## PostgreSQL

| Module | Responsibility |
| --- | --- |
| `DB.Connect` | Hasql pool setup |
| `DB.Opers` | Account authentication and session operations |

---

## HTTP support

| Module | Responsibility |
| --- | --- |
| `HttpSup.JWT` | JWK creation/loading and JWT verification helpers |
| `HttpSup.CorsPolicy` | WAI CORS middleware |

---

# Security status

The service's intended role is security-sensitive.

The current repository therefore needs to be understood as **development
code**, not as a hardened public asset gateway.

Several current behaviours require correction before Internet-facing
deployment.

---

## Authenticated-route enforcement

The private route tree is declared using:

```haskell
Auth '[JWT, Cookie] ClientInfo
```

and each private handler receives:

```haskell
AuthResult ClientInfo
```

However, current asset, file, storage, and client handlers do not
consistently invoke the existing `fromAuthResult` enforcement helper.

For example, the current asset handler accepts `authResult` but does not
inspect it before retrieving the object.

Consequently:

> **the current private-route type declaration must not be assumed to imply
> complete authorization enforcement.**

Every protected handler should reject anything other than:

```text
Authenticated client
```

or authorization should be enforced once at a higher common boundary.

---

## Authentication secrets are currently logged

The development login handler currently writes the submitted secret to
stdout.

This must be removed.

Passwords, secrets, bearer tokens, and private key material should never be
written to ordinary application logs.

---

## JWTs are currently logged

The validation path currently logs the complete token.

That must also be removed before deployment.

---

## Session expiry needs correction

`authorizeNewSession` accepts a requested session duration, but the current
implementation replaces it with a one-year client expiry value.

Session-duration semantics should be made explicit and configured centrally.

JWT cryptographic expiration and application-session expiration should also
be clearly defined rather than relying only on a custom payload field.

---

## Session cancellation is not currently enforced

The database layer contains:

```haskell
checkValidClient
```

which can examine connection cancellation state.

The normal JWT authentication path does not currently call it.

A cryptographically valid token can therefore remain accepted independently
of the intended database cancellation mechanism.

A production implementation needs a deliberate policy for:

```text
short token lifetime
server-side revocation
connection cancellation
key rotation
emergency revocation
```

---

## Password storage assumptions

The current database login query compares:

```text
authentication.secret = supplied secret
```

directly.

The server should not rely on plaintext password storage.

BeeBod's authentication layer should use an appropriate password hashing and
verification mechanism or delegate identity authentication to a dedicated
identity service.

---

## Development credentials

`Assets.Types` contains hard-coded development S3 defaults.

Those values should be removed from production source.

Also note that a **partial** `s3store` configuration currently begins with
those defaults and overrides only supplied fields.

Production configuration should therefore specify every S3 field until this
behaviour is changed.

---

## Storage-path authorization

The `/file/<path...>` endpoint currently maps caller-supplied paths directly
to S3 object keys.

A production authorization model should not equate:

```text
knowing an object path
```

with:

```text
being permitted to access the object
```

Logical asset authorization should remain independent of physical object-key
knowledge.

---

# Production delivery architecture

The current architecture proxies every asset through the Haskell
application.

That provides a simple starting point:

```text
client
   |
   v
assetsrv
   |
   v
S3
```

but it is not the desired end state for high-volume BeeBod media delivery.

A better production architecture separates:

```text
control plane
```

from:

```text
data plane
```

---

## Control plane — assetsrv

`assetsrv` should own decisions such as:

```text
who is the user?
which session is active?
which asset is requested?
may this user access it?
which version is current?
which delivery/cache class applies?
how long may access last?
```

Its output becomes a short-lived cryptographic delivery grant.

---

## Data plane — CDN / object delivery

The delivery layer should own:

```text
large object transfer
Range requests
edge caching
conditional requests
ETag handling
bandwidth
geographic distribution
origin shielding
```

without having to query BeeBod's PostgreSQL database on every byte request.

---

## Target flow

```text
BeeBod client
     |
     | authenticated asset request
     v
+-------------------+
|     assetsrv      |
|-------------------|
| session           |
| ACL               |
| asset resolution  |
| delivery policy   |
+---------+---------+
          |
          | short-lived signed grant
          v
+-------------------+
|    CDN / edge     |
|-------------------|
| validate grant    |
| validate path     |
| validate expiry   |
| Range / caching   |
+---------+---------+
          |
          v
+-------------------+
| private S3 origin |
+-------------------+
```

The object store should remain private.

Public clients should not require origin credentials or unrestricted origin
URLs.

---

# Delivery grants

A future delivery grant can contain claims corresponding to:

```text
subject / user
session
asset or path scope
ACL/policy version
expiry
unique token ID
cache class
```

The important properties are:

```text
short-lived
narrowly scoped
cryptographically signed
auditable
independent of S3 credentials
```

For a single download, a signed URL-like grant may be appropriate.

For a page or application that requires many related private assets, a
short-lived signed cookie can avoid generating one token per request.

The exact mechanism belongs to the delivery-provider integration.

---

# Cache architecture

Private authorization and efficient caching are compatible if the edge
validates access **before** serving from a shared cache.

Conceptually:

```text
request + grant
       |
       v
validate authorization
       |
       v
canonical asset cache key
       |
       +---- cache hit ---> bytes
       |
       `---- cache miss --> private origin
```

The authorization token itself should normally not make otherwise identical
immutable objects produce a unique cache entry for every user.

This requires deliberate edge configuration.

It should not be achieved by simply making private origin URLs public.

---

# Immutable/versioned objects

The production asset model should use stable immutable or explicitly
versioned object identities.

Instead of silently mutating:

```text
asset/<id>
```

the delivery layer should be able to reason about:

```text
asset identity
+
version/content identity
```

This enables aggressive safe caching and predictable invalidation.

The current `Asset` type already contains:

```text
version
```

but current object keys do not yet encode or otherwise enforce immutable
version semantics.

That part of the model therefore remains incomplete.

---

# Range requests

Large media delivery needs:

```text
Range: bytes=...
```

support.

Typical consumers include:

```text
video players
audio players
large-file downloaders
resume-capable clients
media processors
```

The current server downloads the entire S3 object before constructing the
HTTP response.

Range-aware direct delivery should be treated as a major scaling milestone.

In the CDN architecture, Range support should normally be handled by the
delivery layer rather than implemented as expensive application-level
buffering.

---

# Manifest and grant APIs

A future control-plane API can expand beyond direct `GET /asset/<uuid>`.

Useful concepts include:

```text
resolve asset
issue grant
issue manifest
publish JWKS
revoke grant/session
purge asset
inspect delivery state
```

A manifest is particularly useful when one logical application view requires
many assets.

For example:

```json
{
  "expires": "...",
  "assets": [
    {
      "eid": "...",
      "version": 3,
      "contentType": "image/webp",
      "url": "..."
    }
  ]
}
```

The manifest should describe authorized logical assets, not leak storage
credentials.

---

# Key distribution and rotation

If CDN edges validate assetsrv-issued grants, the public signing keys should
be available in a standard machine-readable form such as JWKS.

That enables:

```text
assetsrv
   |
   | signs
   v
delivery grant

assetsrv
   |
   | publishes public keys
   v
CDN / edge
```

Signing keys can then rotate independently of every asset.

The current repository already contains JWK generation/loading primitives,
which provide a useful foundation for this direction.

---

# Revocation and audit

Short token lifetimes should be the first layer of revocation.

The control plane should additionally support:

```text
session revocation
grant revocation where required
ACL-version invalidation
emergency asset withdrawal
CDN purge
key rotation
```

Security-sensitive delivery decisions should also be auditable.

Useful audit information includes:

```text
principal
asset
version
decision
grant ID
timestamp
policy/ACL version
delivery class
```

The audit system should record authorization decisions without logging
passwords or bearer credentials.

---

# Relationship with assetmgr

`assetsrv` and `assetmgr` solve different problems.

They should remain separate applications.

---

## assetsrv

Request-path service:

```text
authentication
authorization
asset resolution
delivery grants
HTTP delivery control
```

It should be:

```text
low latency
concurrent
security focused
request oriented
```

---

## assetmgr

Operational/management tooling:

```text
ingest
metadata maintenance
filesystem import
S3 synchronization
replication
reconciliation
CDN mirroring
repair
publication management
```

It can perform comparatively expensive batch operations that do not belong
inside a user-facing request.

---

## Shared architecture

Conceptually:

```text
                 PostgreSQL
                asset metadata
                  /       \
                 /         \
                v           v
          +----------+  +----------+
          | assetmgr |  | assetsrv |
          +----------+  +----------+
               |             |
         management      delivery
               |             |
               v             v
            object storage / CDN
```

A CDN or alternate object-store mirror should therefore normally be managed
as an additive delivery/storage concern rather than turning `assetsrv` into a
replication daemon.

---

# Development roadmap

A practical evolution from the current repository is as follows.

---

## Phase 0 — Security stabilization

Before expanding the service:

1. enforce `AuthResult` on every private route;
2. remove password/secret logging;
3. remove JWT logging;
4. implement proper password hashing/verification;
5. establish explicit JWT/session expiration;
6. wire session cancellation into authorization or adopt a clear short-lived
   token model;
7. remove embedded development credentials;
8. validate configuration at startup;
9. prevent unrestricted path-based object access; and
10. add security regression tests.

This phase should precede Internet-facing deployment.

---

## Phase 1 — Harden the direct S3 service

Complete the current architecture before introducing a CDN.

Add:

```text
streaming HTTP responses
Range support
correct MIME handling
ETag
Content-Length
Cache-Control
404 mapping
S3 failure classification
asset status checks
consistent version semantics
```

Also replace the placeholder storage/client APIs with either real
implementations or remove them from the public route surface.

---

## Phase 2 — Asset authorization

Introduce explicit asset access decisions.

The access model should answer:

```text
principal
   +
asset
   +
context
   |
   v
allow / deny
```

rather than relying solely on the fact that the caller has a valid JWT.

Authorization should be separate from physical S3 key knowledge.

---

## Phase 3 — Asset lifecycle consistency

Strengthen the PostgreSQL/S3 relationship with:

```text
idempotent writes
orphan reconciliation
missing-object detection
metadata validation
version integrity
checksums
immutable/versioned keys
audit events
```

These operations should coordinate with `assetmgr`.

---

## Phase 4 — Streaming and media performance

Move away from complete in-memory object buffering.

Introduce:

```text
streamed HTTP body
partial retrieval
Range semantics
large-object testing
connection cancellation
backpressure
```

Benchmark with realistic BeeBod media assets rather than only small images.

---

## Phase 5 — Delivery grants

Make assetsrv the delivery authorization control plane.

Implement:

```text
grant issuance
short-lived signing
asset/path scopes
session scope
ACL/policy version
JTI
JWKS publication
audit
revocation policy
```

Keep the existing S3-proxy route available initially as a compatibility
delivery backend.

---

## Phase 6 — CDN data plane

Add a CDN-backed delivery provider while retaining assetsrv as the
authorization service.

The CDN integration should provide:

```text
private origin
edge grant validation
canonical cache keys
Range support
conditional requests
immutable caching
purge
observability
```

CDN deployment should be additive: changing the delivery mechanism should
not require changing BeeBod's canonical asset identity model.

---

## Phase 7 — Multiple delivery backends

Once the contract is stable, assetsrv can expose the same logical asset
through alternative physical delivery systems.

Conceptually:

```text
AssetRef
   |
   v
DeliveryPolicy
   |
   +-- direct S3 proxy
   +-- signed CDN
   +-- internal service URL
   `-- future provider
```

The application should reason about logical assets rather than provider
URLs.

---

# Testing strategy

The current test suite contains only:

```haskell
main = putStrLn "Test suite not yet implemented"
```

This should be replaced before the service is relied upon as a security
boundary.

---

## Unit tests

Important units include:

```text
configuration merging
environment-path expansion
JWT creation/validation
CORS policy
S3 object-key construction
asset metadata mapping
API error mapping
authorization decisions
```

---

## Route tests

Use Servant/WAI testing to verify:

```text
anonymous route access
missing JWT
invalid JWT
expired JWT
revoked session
valid JWT
asset allowed
asset denied
asset not found
S3 failure
database failure
```

Every private route should have an explicit unauthorized test.

---

## PostgreSQL integration tests

Use a disposable PostgreSQL database to test:

```text
credential lookup
connection creation
connection cancellation
asset metadata lookup
asset status
asset versions
```

---

## S3 integration tests

Use MinIO or another test S3 service for:

```text
put
get
stream
missing object
large object
partial retrieval
object metadata
concurrent retrieval
```

---

## End-to-end tests

An end-to-end test should eventually cover:

```text
create user
   |
   v
login
   |
   v
receive token
   |
   v
request permitted asset
   |
   v
receive expected bytes
   |
   v
revoke session
   |
   v
same request denied
```

Later CDN tests should replace the direct byte step with grant issuance and
edge validation.

---

## Performance tests

Asset services need tests that are different from ordinary JSON APIs.

Measure:

```text
requests per second
time to first byte
memory per active download
large-file concurrency
Range performance
S3 latency
CDN cache-hit ratio
origin bandwidth
```

A server that performs well for 50 KB images may behave very differently for
multi-gigabyte video.

---

# Design principles

## Keep PostgreSQL and object storage separate

PostgreSQL should own:

```text
identity
metadata
relationships
authorization state
```

Object storage should own:

```text
binary content
```

Do not move large binaries into ordinary relational rows simply to simplify
the API.

---

## Use stable asset identities

Clients should identify assets through stable logical IDs such as UUIDs.

Storage bucket names, CDN host names, and physical object keys are deployment
details.

---

## Do not expose origin credentials

Clients should never need the S3 access and secret keys used by the service.

---

## Authenticate once, authorize every asset

A valid session means:

```text
"we know who this is"
```

It does not automatically mean:

```text
"this user may read every object"
```

Identity and asset authorization should remain separate decisions.

---

## Make large-object delivery streamable

Avoid designs where asset size directly becomes application-process memory
consumption.

---

## Prefer immutable versions

Immutable/versioned objects simplify:

```text
caching
retries
reproducibility
audit
rollback
CDN operation
```

---

## Keep management off the request path

Operations such as reconciliation and CDN replication belong in `assetmgr`
or similar operational tooling.

The delivery server should not pause user requests to perform batch
maintenance.

---

## Preserve provider independence

BeeBod should reason about:

```text
asset EID
version
authorization
delivery policy
```

rather than hard-coding one CDN or object-store vendor throughout the
application.

---

## Fail closed

When authentication, authorization, metadata lookup, or grant validation is
ambiguous:

```text
deny access
```

rather than guessing.

This principle is especially important for private assets.

---

# Known limitations

The following limitations describe the current repository rather than the
target architecture.

### Private handlers do not currently enforce `AuthResult`

The route structure is authenticated, but individual private handlers ignore
the authorization result.

### Login currently logs secrets

This must be removed.

### Token validation currently logs JWTs

This must also be removed.

### Session cancellation is not connected to request validation

The database operation exists but is unused in normal authorization.

### Asset authorization is not per-object

There is no implemented ACL lookup for an individual asset.

### `/file` exposes direct object-key addressing

This bypasses asset metadata and currently provides no asset-level policy.

### Asset responses are buffered

The entire object is read before response construction.

### No HTTP Range handling exists

Large-media seeking/resume behaviour is therefore absent.

### MIME handling is incomplete

`/asset` uses database content type.

`/file` currently always reports:

```text
image/jpeg
```

### Versioning is incomplete

The metadata type contains a version, but S3 object naming currently uses
only the asset EID.

### Asset upload is not exposed by the current HTTP API

Useful write functions exist in the library but storage HTTP handlers remain
placeholders.

### Database/object writes are not transactional

An S3 object can become orphaned if metadata insertion subsequently fails.

### No schema migration is included

The required PostgreSQL tables must currently be provisioned elsewhere.

### S3 configuration contains development defaults

These should be eliminated for production.

### Standalone builds depend on a local `minio-hs`

The Stack file currently references a developer-workspace path.

### Test suite is a placeholder

Automated verification has not yet been established.

---

# Repository housekeeping

The repository has moved beyond several pieces of inherited package
metadata.

`package.yaml` still references:

```text
hugdro/assetsrv
```

for repository metadata and README links.

These should be updated to:

```text
whatsupfudd/01_bb_assetsrv
```

The package description is also still generic rather than describing the
actual BeeBod role.

---

## Naming cleanup

`Api.Types` currently calls the request-handler monad:

```haskell
AIServerApp
```

which appears to have been inherited from another FUDD service.

Renaming this to something such as:

```haskell
AssetSrvApp
```

would reduce confusion between `assetsrv` and the separate AI Server
application.

---

## API cleanup

The current client POST routes conflict structurally and should be assigned
distinct paths.

Placeholder routes should either be:

```text
implemented
```

or:

```text
removed/gated
```

rather than appearing as functional public API.

---

## Configuration cleanup

The CLI help currently states a different default configuration location
from the implementation.

The implementation uses:

```text
~/.fudd/assetsrv/config.yaml
```

which should become the single documented convention.

---

## Dependency cleanup

Replace:

```yaml
extra-deps:
  - ../../../../Haskell/Minio/minio-hs
```

with a reproducible project dependency.

---

## Warning policy

The project already enables a useful selection of GHC warnings.

Once the current development issues are resolved, enabling:

```text
-Wall
```

and progressively eliminating suppressions would strengthen the service.

---

# Long-term position

The durable architectural role of `assetsrv` is not:

```text
"a small web wrapper around S3"
```

but:

```text
"the trusted asset-delivery control plane for BeeBod/FUDD"
```

The distinction becomes increasingly important as the ecosystem moves from:

```text
small development assets
```

to:

```text
images
audio
video
AI-generated media
large downloadable artifacts
private user data
globally distributed delivery
```

The target system should therefore evolve from:

```text
JWT client
   |
   v
assetsrv
   |
   v
S3 bytes
```

toward:

```text
                     BeeBod / FUDD
                           |
                           v
                    identity / ACL
                           |
                           v
                     +-----------+
                     | assetsrv  |
                     |-----------|
                     | resolve   |
                     | authorize |
                     | grant     |
                     | audit     |
                     +-----+-----+
                           |
                      signed grant
                           |
                           v
                     +-----------+
                     | CDN/edge  |
                     |-----------|
                     | validate  |
                     | cache     |
                     | Range     |
                     | deliver   |
                     +-----+-----+
                           |
                           v
                    private storage
```

This preserves the most important separation:

```text
assetsrv decides whether bytes may be delivered;
the delivery infrastructure moves those bytes efficiently.
```

That architecture lets BeeBod strengthen security and auditability without
turning the application server into a global media-transfer bottleneck.

---

# License

The package declares the **BSD-3-Clause** license.

See the repository's `LICENSE` file for the authoritative license text.