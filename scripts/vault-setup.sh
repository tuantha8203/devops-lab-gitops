#!/usr/bin/env bash
# Khởi tạo Vault, một lần cho mỗi cluster. Chạy lại cũng không sao: bước nào xong rồi thì bỏ qua.
#
# Khóa mở và root token được lưu ở ~/.config/devops-lab/vault-keys.json, ngoài Git.
# Mất file này là mất mọi thứ trong Vault. Production thật thì chia khóa cho nhiều người
# giữ, hoặc để dịch vụ quản lý khóa của cloud tự mở.
set -euo pipefail

KEYS_FILE=${VAULT_KEYS_FILE:-$HOME/.config/devops-lab/vault-keys.json}
export VAULT_KEYS_FILE=$KEYS_FILE
context=${KUBE_CONTEXT:-kind-devops-lab}
k() { kubectl --context "$context" "$@"; }

k -n vault wait --for=jsonpath='{.status.phase}'=Running pod/vault-0 --timeout=180s >/dev/null
# "vault status" trả mã lỗi 2 khi Vault đang khóa, không phải là hỏng.
status=$(k -n vault exec vault-0 -- vault status -format=json 2>/dev/null || true)
[ -n "$status" ] || { echo "Vault chưa trả lời, chờ một chút rồi chạy lại" >&2; exit 1; }

if [ "$(jq -r .initialized <<<"$status")" = false ]; then
  if [ -e "$KEYS_FILE" ]; then
    echo "$KEYS_FILE đã có, nhưng Vault này còn trống. Đó là khóa của cluster cũ, đổi tên file rồi chạy lại." >&2
    exit 1
  fi
  mkdir -p "$(dirname "$KEYS_FILE")"
  (umask 077 && k -n vault exec vault-0 -- \
    vault operator init -key-shares=1 -key-threshold=1 -format=json >"$KEYS_FILE")
  echo "Đã khởi tạo, khóa nằm ở $KEYS_FILE"
fi

"$(dirname "$0")/vault-unseal.sh"

# Chạy lệnh trong pod Vault. Dòng đầu của stdin là token, phần còn lại là dữ liệu của lệnh.
in_vault() {
  { jq -r .root_token "$KEYS_FILE"; cat; } |
    k -n vault exec -i vault-0 -- sh -ec 'read -r VAULT_TOKEN; export VAULT_TOKEN; '"$1"
}

in_vault '
  vault secrets list -format=json | grep -q "\"secret/\"" || vault secrets enable -path=secret kv-v2
  vault auth list -format=json | grep -q "\"kubernetes/\"" || vault auth enable kubernetes
  vault write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc
  vault policy write shop -
  vault write auth/kubernetes/role/shop \
    bound_service_account_names=shop-secrets-reader \
    bound_service_account_namespaces=shop-prod \
    audience=vault token_policies=shop token_ttl=1h
' <<'POLICY'
path "secret/data/shop" {
  capabilities = ["read"]
}
POLICY

if in_vault 'vault kv get secret/shop' </dev/null >/dev/null 2>&1; then
  echo "secret/shop đã có, giữ nguyên"
elif existing=$(k -n shop-prod get secret shop-secrets -o json 2>/dev/null); then
  # Database đã tạo bằng mật khẩu này rồi, sinh mật khẩu mới là app không vào được nữa.
  jq '.data | {POSTGRES_PASSWORD, RECEIPT_SECRET} | map_values(@base64d)' <<<"$existing" |
    in_vault 'vault kv put secret/shop - >/dev/null'
  echo "Đã chép mật khẩu đang dùng vào secret/shop"
else
  jq -n --rawfile a <(openssl rand -hex 16) --rawfile b <(openssl rand -hex 32) \
    '{POSTGRES_PASSWORD: ($a | rtrimstr("\n")), RECEIPT_SECRET: ($b | rtrimstr("\n"))}' |
    in_vault 'vault kv put secret/shop - >/dev/null'
  echo "Đã tạo mật khẩu mới trong secret/shop"
fi
