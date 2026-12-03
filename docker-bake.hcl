# Shared by publish.yml (through docker/github-builder's bake.yml) and local builds.
#
# Local builds for the native platform only:
#   NATIVE=1 docker buildx bake image --load

# Project revision; CI passes the commit SHA. With REPOSITORY_URL, it sets the
# image's source and revision OCI labels.
variable "REVISION" {
  default = ""
}

# This repository's web URL; CI passes it.
variable "REPOSITORY_URL" {
  default = ""
}

# The base stage's image, as pinned in its FROM line; CI reads them from the Dockerfile.
variable "BASE_NAME" {
  default = ""
}

variable "BASE_DIGEST" {
  default = ""
}

# Rebuild without using the BuildKit cache.
variable "NO_CACHE" {
  type    = bool
  default = false
}

# Build only for the host's architecture (as linux/<arch>).
variable "NATIVE" {
  type    = bool
  default = false
}

variable "TAG" {
  default = "devcontainer-fedora:local"
}

function "platforms" {
  params = [native]
  result = native ? ["linux/${split("/", BAKE_LOCAL_PLATFORM)[1]}"] : ["linux/amd64", "linux/arm64"]
}

group "default" {
  targets = ["image"]
}

target "image" {
  context    = "."
  dockerfile = "Dockerfile"
  platforms  = platforms(NATIVE)
  tags       = [TAG]
  no-cache   = NO_CACHE
  # Left out when the build doesn't say, rather than set empty.
  labels = merge(
    {
      "org.opencontainers.image.title"       = "devcontainer-fedora"
      "org.opencontainers.image.description" = "Fedora 45 image for GitHub Actions CI and OpenShell agent sandboxes."
      "org.opencontainers.image.vendor"      = "frithuz"
    },
    REVISION != "" && REPOSITORY_URL != "" ? {
      "org.opencontainers.image.source"   = REPOSITORY_URL
      "org.opencontainers.image.revision" = REVISION
    } : {},
    BASE_NAME != "" && BASE_DIGEST != "" ? {
      "org.opencontainers.image.base.name"   = BASE_NAME
      "org.opencontainers.image.base.digest" = BASE_DIGEST
    } : {},
  )
}
