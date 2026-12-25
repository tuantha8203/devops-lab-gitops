# devops-lab-gitops

Repo này mô tả prod đang chạy cái gì. Argo CD trong cluster theo dõi nhánh `main` và tự đưa cluster về đúng như ở đây.

Code của app và cấu hình cluster kind nằm ở [devops-lab](https://github.com/tuantha8203/devops-lab).

| Thư mục | Nội dung |
| --- | --- |
| `apps/` | Khai báo cho Argo CD: có những ứng dụng nào, lấy từ thư mục nào |
| `charts/shop-service/` | Helm chart dùng chung cho `orders` và `payments` |
| `values/` | Phần riêng của từng service: tag image, số pod, cấu hình |
| `infra/` | Namespace, PostgreSQL, Gateway, khai báo lấy secret từ Vault |
| `argocd/` | Cấu hình cài Argo CD |
| `scripts/` | Khởi tạo và mở khóa Vault |

## Thay đổi prod

Sửa file, commit và đưa vào `main`. Argo CD kiểm tra Git vài phút một lần rồi tự đồng bộ. Không dùng `kubectl apply`, `kubectl scale` hay `helm upgrade` cho những thứ có trong repo này: sửa tay sẽ bị đưa về như Git.

Muốn quay về bản cũ thì `git revert` commit đó. Migration đã chạy trong database thì **không** được hoàn tác theo.

## Dựng từ đầu

Cần một cluster đã tạo theo README của `devops-lab`. Chạy trong thư mục của repo này:

```bash
# 1. Envoy Gateway
helm install envoy-gateway oci://docker.io/envoyproxy/gateway-helm --version v1.10.1 \
  -n envoy-gateway-system --create-namespace --wait

# 2. Argo CD
helm install argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 10.20.14 \
  -n argocd --create-namespace -f argocd/values.yaml --wait

# 3. Argo CD tự cài phần còn lại
kubectl apply -f apps/root.yaml
kubectl -n argocd get applications -w   # chờ tới khi có vault, rồi Ctrl+C

# 4. Khởi tạo Vault và tạo mật khẩu. Trước bước này database và orders chưa chạy được
scripts/vault-setup.sh
```

Xong thì gọi thử:

```bash
curl -H 'content-type: application/json' \
  -d '{"customer_id":"cus_1","amount":150000}' http://shop.localhost/orders
```

## Secret

```text
Vault (secret/shop) → Vault Secrets Operator → Secret shop-secrets → biến môi trường của orders và database
```

Trong Git chỉ có tên của secret. Khóa mở Vault và root token nằm ở `~/.config/devops-lab/vault-keys.json` trên máy đã chạy `vault-setup.sh`. **Mất file này là mất mọi thứ trong Vault.**

Pod Vault khởi động lại, kể cả khi tắt mở máy, thì Vault bị khóa. App đang chạy không bị ảnh hưởng, vì Secret đã nằm sẵn trong Kubernetes, nhưng secret mới đổi sẽ không được cập nhật cho tới khi mở khóa:

```bash
scripts/vault-unseal.sh
```

Xem secret trong Vault:

```bash
jq -r .root_token ~/.config/devops-lab/vault-keys.json   # dùng để đăng nhập
kubectl -n vault port-forward svc/vault 8200:8200        # rồi mở http://localhost:8200
```

Đổi secret trong Vault thì khoảng một phút sau `orders` tự khởi động lại để nhận giá trị mới. Riêng `POSTGRES_PASSWORD` phải đổi cả trong database (`ALTER USER app PASSWORD ...`), chỉ đổi trong Vault thì `orders` không kết nối được nữa.

## Giao diện Argo CD

```bash
kubectl -n argocd port-forward svc/argocd-server 8443:443
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

Mở https://localhost:8443, user `admin`, mật khẩu là kết quả của lệnh thứ hai. Trình duyệt sẽ cảnh báo chứng chỉ, vì đây là chứng chỉ Argo CD tự tạo.

| Trạng thái | Nghĩa là |
| --- | --- |
| `Synced` | cluster giống Git |
| `OutOfSync` | cluster khác Git, sắp được đồng bộ hoặc đồng bộ bị lỗi |
| `Healthy` | các pod chạy tốt |
| `Progressing`, `Degraded` | đang cập nhật, hoặc cập nhật bị lỗi |
