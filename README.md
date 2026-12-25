# devops-lab-gitops

Repo này mô tả prod đang chạy cái gì. Argo CD trong cluster theo dõi nhánh `main` và tự đưa cluster về đúng như ở đây.

Code của app và cấu hình cluster kind nằm ở [devops-lab](https://github.com/tuantha8203/devops-lab).

| Thư mục | Nội dung |
| --- | --- |
| `apps/` | Khai báo cho Argo CD: có những ứng dụng nào, lấy từ thư mục nào |
| `charts/shop-service/` | Helm chart dùng chung cho `orders` và `payments` |
| `values/` | Phần riêng của từng service: tag image, số pod, cấu hình |
| `infra/` | Namespace, PostgreSQL, Gateway |
| `argocd/` | Cấu hình cài Argo CD |

## Thay đổi prod

Sửa file, commit và đưa vào `main`. Argo CD kiểm tra Git vài phút một lần rồi tự đồng bộ. Không dùng `kubectl apply`, `kubectl scale` hay `helm upgrade` cho những thứ có trong repo này: sửa tay sẽ bị đưa về như Git.

Muốn quay về bản cũ thì `git revert` commit đó. Migration đã chạy trong database thì **không** được hoàn tác theo.

## Dựng từ đầu

Cần một cluster đã tạo theo README của `devops-lab`. Chạy trong thư mục của repo này:

```bash
# 1. Namespace và mật khẩu. Mật khẩu chỉ nằm trong cluster, không ghi vào Git.
kubectl apply -f infra/k8s/namespace.yaml
kubectl -n shop-prod create secret generic shop-secrets \
  --from-literal=POSTGRES_PASSWORD="$(openssl rand -hex 16)" \
  --from-literal=RECEIPT_SECRET="$(openssl rand -hex 32)"

# 2. Envoy Gateway
helm install envoy-gateway oci://docker.io/envoyproxy/gateway-helm --version v1.10.1 \
  -n envoy-gateway-system --create-namespace --wait

# 3. Argo CD
helm install argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 10.20.14 \
  -n argocd --create-namespace -f argocd/values.yaml --wait

# 4. Từ đây trở đi Argo CD tự làm hết
kubectl apply -f apps/root.yaml
kubectl -n argocd get applications -w
```

Xong thì gọi thử:

```bash
curl -H 'content-type: application/json' \
  -d '{"customer_id":"cus_1","amount":150000}' http://shop.localhost/orders
```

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
