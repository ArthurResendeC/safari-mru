#!/usr/bin/env bash
# Gera o JS, recompila o app container e reabre (o Safari não tem hot reload).
#
# Assinatura:
#   - Com Team ID (env SAFARI_MRU_TEAM ou arquivo .team-id): assina com o seu
#     certificado "Apple Development" (Apple ID grátis serve). A extensão carrega
#     sem "Permitir Extensões Não Assinadas".
#   - Sem Team ID: assinatura local (ad-hoc). Exige "Permitir Extensões Não
#     Assinadas", que o Safari desliga a cada reinício.
set -euo pipefail
cd "$(dirname "$0")"

node extension/build.ts

TEAM="${SAFARI_MRU_TEAM:-}"
if [[ -z "$TEAM" && -f .team-id ]]; then
  TEAM="$(tr -d '[:space:]' < .team-id)"
fi

if [[ -n "$TEAM" ]]; then
  SIGNING=(DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates)
else
  echo "Sem Team ID: usando assinatura ad-hoc (veja o README)." >&2
  SIGNING=(CODE_SIGN_IDENTITY="-")
fi

pkill -x SafariMRU || true
xcodebuild -project xcode/SafariMRU/SafariMRU.xcodeproj -scheme SafariMRU \
  -configuration Debug -derivedDataPath build "${SIGNING[@]}" build -quiet
open build/Build/Products/Debug/SafariMRU.app
