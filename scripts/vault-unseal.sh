#!/usr/bin/env bash
# Mở khóa Vault. Chạy mỗi khi pod Vault khởi động lại, kể cả sau khi tắt mở máy.
set -euo pipefail

KEYS_FILE=${VAULT_KEYS_FILE:-$HOME/.config/devops-lab/vault-keys.json}
context=${KUBE_CONTEXT:-kind-devops-lab}

[ -f "$KEYS_FILE" ] || { echo "Không thấy $KEYS_FILE. Vault chưa khởi tạo thì chạy scripts/vault-setup.sh" >&2; exit 1; }

# Khóa đi qua stdin, để không lộ trong danh sách process.
jq -j '.unseal_keys_b64[0]' "$KEYS_FILE" |
  kubectl --context "$context" -n vault exec -i vault-0 -- vault write -field=sealed sys/unseal key=- >/dev/null

kubectl --context "$context" -n vault wait --for=condition=Ready pod/vault-0 --timeout=60s >/dev/null
echo "Vault đã mở khóa"
