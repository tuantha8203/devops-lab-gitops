# devops-lab-gitops

Repo này mô tả prod đang chạy cái gì. Argo CD trong cluster theo dõi nhánh `main` và tự đưa cluster về đúng như ở đây.

Code của app và cấu hình cluster kind nằm ở [devops-lab](https://github.com/tuantha8203/devops-lab).

| Thư mục | Nội dung |
| --- | --- |
| `apps/` | Khai báo cho Argo CD: có những ứng dụng nào, lấy từ thư mục nào |
| `charts/shop-service/` | Helm chart dùng chung cho `orders` và `payments` |
| `values/` | Phần riêng của từng service: tag image, số pod, cấu hình |
| `infra/` | Namespace, PostgreSQL, Gateway, Elasticsearch, Jaeger, dashboard Grafana, khai báo lấy secret từ Vault |
| `argocd/` | Cấu hình cài Argo CD |
| `scripts/` | Khởi tạo và mở khóa Vault |

## Thay đổi prod

Sửa file, commit và đưa vào `main`. Argo CD kiểm tra Git vài phút một lần rồi tự đồng bộ. Không dùng `kubectl apply`, `kubectl scale` hay `helm upgrade` cho những thứ có trong repo này: sửa tay sẽ bị đưa về như Git.

Muốn quay về bản cũ thì `git revert` commit đó. Migration đã chạy trong database thì **không** được hoàn tác theo.

## Tự thêm bớt pod

`orders` có HPA: 2 pod lúc bình thường, tối đa 6 pod khi CPU trung bình vượt 60% **requests**. Chỉnh ở mục `autoscaling` trong `values/orders.yaml`. `payments` luôn chạy đúng số pod ghi ở `replicas`.

```bash
kubectl -n shop-prod get hpa
kubectl top pods -n shop-prod
```

- Service nào bật `autoscaling` thì chart không ghi `replicas` nữa, để Argo CD không kéo số pod về như trong Git.
- Lúc mới bật cho một service đang chạy, số pod tụt xuống 1 trong vài giây rồi HPA đưa về 2. Chỉ xảy ra một lần, nhưng nên làm lúc ít khách.
- Tăng `maxReplicas` hay `DB_POOL_MAX` thì phải tính lại tổng số kết nối tới database, cách tính ghi ngay trong file đó.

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

## Xem số liệu

```text
orders, payments → OpenTelemetry Collector → Prometheus → Grafana
```

```bash
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
```

Mở http://localhost:3000, vào **Explore**, chọn nguồn **Prometheus**. Vài câu truy vấn hay dùng:

| Muốn biết | PromQL |
| --- | --- |
| Số request mỗi giây | `sum by (job, http_route) (rate(http_server_request_duration_seconds_count[2m]))` |
| Tỉ lệ lỗi 5xx | `sum by (job) (rate(http_server_request_duration_seconds_count{http_response_status_code=~"5.."}[2m])) / sum by (job) (rate(http_server_request_duration_seconds_count[2m]))` |
| p95 của `POST /orders` | `histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{job="orders", http_route="/orders", http_request_method="POST"}[2m])))` |
| CPU của từng pod | `sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="shop-prod", container!=""}[2m]))` |
| Tỉ lệ bị bóp CPU | `sum by (pod) (rate(container_cpu_cfs_throttled_periods_total{namespace="shop-prod"}[2m])) / sum by (pod) (rate(container_cpu_cfs_periods_total{namespace="shop-prod"}[2m]))` |

Câu tính tỉ lệ lỗi không ra dòng nào nghĩa là chưa có lỗi 5xx nào. Prometheus chỉ giữ 3 ngày gần nhất.

## Xem dashboard

Mở Grafana như ở trên, vào **Dashboards**, chọn **Shop** (hoặc mở thẳng http://localhost:3000/d/shop).

- **Hàng 1, four golden signals:** user có ổn không? Xem độ trễ, lượng request, tỉ lệ lỗi 5xx và tài nguyên sắp đầy nhất.
- **Hàng 2, USE:** nếu không ổn thì do đâu? Xem CPU, bộ nhớ, connection pool của từng pod, và số pod đang chạy.

Dashboard nằm trong `infra/monitoring/dashboards/shop.yaml`, nên xóa pod Grafana vẫn còn. Muốn sửa thì sửa thử trên Grafana, xuất JSON rồi dán vào file đó và commit.

Biểu đồ OOMKilled đứng yên ở 0 dù pod bị khởi động lại với mã thoát 137 thì kiểm tra giới hạn inotify của máy: hết inotify thì Kubernetes ghi lý do là `Error`, không phải `OOMKilled`.

## Xem log

```text
app in ra stdout → Collector trên mỗi node → Elasticsearch → Grafana
```

Trong Grafana, vào **Explore**, chọn nguồn **Elasticsearch**, chọn kiểu truy vấn **Logs**. Vài câu hay dùng:

| Muốn tìm | Câu truy vấn |
| --- | --- |
| Request chậm hơn 1 giây | `attributes.duration_ms:>1000` |
| Request bị lỗi 5xx của `orders` | `resource.attributes.service.name:orders AND attributes.status:>=500` |
| Log lỗi của app | `resource.attributes.k8s.namespace.name:"shop-prod" AND severity_text:error` |
| Mọi log của một pod, kể cả pod đã chết | `resource.attributes.k8s.pod.name:"<tên pod>"` |

Log giữ ít nhất 3 ngày rồi tự xóa. Chỉ gom log của pod trên hai worker, không có control plane.

## Xem trace

```text
orders, payments → OpenTelemetry Collector → Jaeger → Elasticsearch
                                               ↑
                                            Grafana
```

Một trace cho thấy thời gian của một request nằm ở đâu: `orders`, `payments`, đối tác hay database.

- **Từ log sang trace:** mở một dòng log của app, bấm **Xem trace** ở trường `trace_id`.
- **Từ trace sang log:** bấm **Related logs** trong trace, ra log của mọi service trong request đó.
- **Tìm trace chậm:** vào **Explore**, chọn nguồn **Jaeger**, kiểu **Search**, chọn service `orders` và đặt **Min Duration**, ví dụ `1s`.

Trace giữ khoảng 3 ngày rồi tự xóa.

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
