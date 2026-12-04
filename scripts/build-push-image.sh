#!/usr/bin/env bash
# Build ONE service image for linux/arm64 and push it to ECR (PETPLAT-85).
# Manual/initial builds only — CI (E-10) owns subsequent builds.
#
# Usage: scripts/build-push-image.sh <service> [--env dev|prod] [--tag <tag>] [--app-repo <path>] [--no-push]
#   <service>   config-server | discovery-server | api-gateway | customers-service |
#               visits-service | vets-service | genai-service | admin-server
#   --env       ECR namespace petclinic-{env} (default: dev)
#   --tag       image tag (default: short commit SHA of the app repo; never "latest")
#   --app-repo  path to spring-petclinic-microservices (default: ../spring-petclinic-microservices)
#   --no-push   build only
#
# Needs only Docker (no local JDK): the JAR is built in a maven:3.9-eclipse-temurin-17
# container with the app repo mounted READ-ONLY, then the app's docker/Dockerfile is
# built with --platform linux/arm64 (QEMU on x86 hosts). Builds one image at a time
# to keep memory low. Run scripts/ecr-login.sh first.
set -euo pipefail

REGION="ap-southeast-2"
ENVIRONMENT="dev"
TAG=""
PUSH=1
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_REPO="${SCRIPT_DIR}/../../spring-petclinic-microservices"
MAVEN_IMAGE="maven:3.9-eclipse-temurin-17"

# Runtime ports (CLAUDE.md service table). Not taken from pom.xml: several
# pom docker.image.exposed.port values are wrong (docs/technical-spec.md).
declare -A PORTS=(
  [config-server]=8888 [discovery-server]=8761 [api-gateway]=8080
  [customers-service]=8081 [visits-service]=8082 [vets-service]=8083
  [genai-service]=8084 [admin-server]=9090
)

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; }

SERVICE="${1:-}"
[[ -z "$SERVICE" || "$SERVICE" == -h || "$SERVICE" == --help ]] && { usage; exit 0; }
shift
[[ -n "${PORTS[$SERVICE]:-}" ]] || { echo "ERROR: unknown service '$SERVICE'." >&2; usage >&2; exit 2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)      ENVIRONMENT="${2:?}"; shift 2 ;;
    --tag)      TAG="${2:?}"; shift 2 ;;
    --app-repo) APP_REPO="${2:?}"; shift 2 ;;
    --no-push)  PUSH=0; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ "$ENVIRONMENT" == dev || "$ENVIRONMENT" == prod ]] || { echo "ERROR: --env must be dev or prod." >&2; exit 2; }

APP_REPO="$(cd "$APP_REPO" && pwd)"
MODULE="spring-petclinic-${SERVICE}"
[[ -d "${APP_REPO}/${MODULE}" ]] || { echo "ERROR: ${APP_REPO}/${MODULE} not found." >&2; exit 1; }

[[ -z "$TAG" ]] && TAG="$(git -C "$APP_REPO" rev-parse --short=7 HEAD)"
[[ "$TAG" == latest ]] && { echo "ERROR: 'latest' is not allowed." >&2; exit 2; }

ACCOUNT_ID="$(aws sts get-caller-identity --region "$REGION" --query Account --output text)"
IMAGE="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com/petclinic-${ENVIRONMENT}/${SERVICE}:${TAG}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Docker Desktop on Windows needs a Windows-style path for bind mounts from Git Bash.
to_mount() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }

echo "==> [1/3] Maven package ${MODULE} (tests skipped, repo mounted read-only)"
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(to_mount "$APP_REPO"):/src:ro" \
  -v "$(to_mount "$WORK"):/out" \
  -v petclinic-m2-cache:/root/.m2 \
  -e MAVEN_OPTS="-Xmx768m" \
  "$MAVEN_IMAGE" bash -euc "
    cp -r /src /build && cd /build
    mvn -B -q -DskipTests -pl ${MODULE} -am package
    cp ${MODULE}/target/${MODULE}-*.jar /out/
  "

JAR="$(cd "$WORK" && ls ${MODULE}-*.jar | grep -v -- '-plain\.jar$' | head -1)"
[[ -n "$JAR" ]] || { echo "ERROR: no JAR produced." >&2; exit 1; }
echo "    built ${JAR}"

echo "==> [2/3] docker build --platform linux/arm64 -> ${IMAGE}"
docker build \
  --platform linux/arm64 \
  -f "${APP_REPO}/docker/Dockerfile" \
  --build-arg "ARTIFACT_NAME=${JAR%.jar}" \
  --build-arg "EXPOSED_PORT=${PORTS[$SERVICE]}" \
  --label "org.opencontainers.image.revision=$(git -C "$APP_REPO" rev-parse HEAD)" \
  --label "org.opencontainers.image.title=${SERVICE}" \
  -t "$IMAGE" \
  "$WORK"

ARCH="$(docker image inspect "$IMAGE" --format '{{.Os}}/{{.Architecture}}')"
[[ "$ARCH" == linux/arm64 ]] || { echo "ERROR: image is ${ARCH}, expected linux/arm64." >&2; exit 1; }

if [[ "$PUSH" == 1 ]]; then
  echo "==> [3/3] docker push (up to 3 attempts; finished layers are skipped on retry)"
  for attempt in 1 2 3; do
    if docker push "$IMAGE"; then break; fi
    [[ "$attempt" == 3 ]] && { echo "ERROR: push failed after 3 attempts." >&2; exit 1; }
    echo "    push attempt ${attempt} failed; retrying in 10s..." >&2
    sleep 10
  done
else
  echo "==> [3/3] push skipped (--no-push)"
fi
echo "DONE ${SERVICE} ${ARCH} ${IMAGE}"
