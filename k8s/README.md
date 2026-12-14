# GroundedAgent 本地 Kubernetes 部署（kind）

这是**本地演示用**的部署：单节点、开发用密钥、没有 Ingress 和 TLS。目标是"能跑起来、能回答问题"，不是生产配置。

```
浏览器 ─► web（nginx：Vue 静态文件，反代 /api 和 /auth）─► api（FastAPI，1 副本，PVC 挂 /data）
                                                              ├─► postgres（PVC）
                                                              ├─► 对话模型：阿里云百炼 qwen-plus
                                                              │   （OpenAI 兼容接口，key 来自 Secret llm-dotenv）
                                                              └─► 向量检索：宿主机 Ollama bge-m3
                                                                  （host.docker.internal:11434，可选）
```

- **对话模型**：百炼 `qwen-plus`，走它的 OpenAI 兼容接口。代码里这条通道叫 `deepseek`（`llm_provider.py` 中通用的 OpenAI 兼容客户端），所以配置项是 `LLM_PROVIDER=deepseek`、`DEEPSEEK_BASE_URL`、`DEEPSEEK_MODEL`，实际连的是百炼。
- **API key 只从 `.env` 文件读**，不读环境变量（这是 `llm_provider.py` 的设计）。所以 key 放在 Secret `llm-dotenv` 里，以文件形式挂到 `/etc/llm/.env`，再用 `LLM_DOTENV=/etc/llm/.env` 指向它。
- **向量检索**（`bge-m3`）固定走 Ollama。Ollama 不可用时，知识库检索会自动退回 BM25 关键词检索，问答照常可用。本机目前没有装 Ollama，跑的就是这种模式。
- 想改用本地模型：把 `10-configmap.yaml` 里的 `LLM_PROVIDER` 改成 `"ollama"`。注意：在这台机器上，`qwen3:4b` 经常把 512 token 的决策预算用在推理文字上，最后只回一句兜底的拒答。

## 文件说明

| 文件 | 作用 |
|---|---|
| `kind/cluster.yaml` | kind 集群定义：一个名为 `groundedagent` 的控制面节点。放在子目录里，是为了避免 `kubectl apply -f k8s/` 把它当成普通资源去应用。 |
| `00-namespace.yaml` | 命名空间 `groundedagent`，其余资源都在这里面。 |
| `10-configmap.yaml` | `app-config`：API 的非敏感环境变量（模型提供方、百炼地址和模型名、`LLM_DOTENV`、向量检索用的 Ollama 地址、数据目录 `/data`、向量缓存目录）。`nginx-config`：挂进 `web` 的 nginx 站点配置。 |
| `20-secret.yaml` | `app-secret`：`JWT_SECRET`（签发登录 token）、PostgreSQL 用户名/密码/库名、`AFTERSALES_DB_URL`（含密码，所以放这里）。**都是开发用的值。** |
| *（没有文件）* Secret `llm-dotenv` | 大模型 API key。从本地被 git 忽略的 `.env` 用 `kubectl create secret` 创建（见部署第 4 步），挂进 api Pod 的 `/etc/llm/.env`。**key 不会写进任何 YAML。** |
| `30-postgres.yaml` | PVC + Deployment + Service `postgres`（PostgreSQL 16，存售后业务表和动作表）。策略是 `Recreate`，保证同一份数据目录不会被两个数据库同时打开。 |
| `40-api.yaml` | PVC + Deployment + Service `api`（8000 端口）。init 容器先等 PostgreSQL 就绪；就绪和存活探针都打 `/api/health`；配置通过 `envFrom` 读 ConfigMap 和 Secret；`llm-dotenv` 以文件方式挂载，`optional: true`，没有这个 Secret 时 Pod 也能启动。 |
| `50-web.yaml` | Deployment + Service `web`（80 端口）：nginx 托管构建好的 Vue 前端。 |

镜像（在仓库根目录构建）：

| 镜像 | Dockerfile |
|---|---|
| `groundedagent-api:dev` | `Dockerfile`（python:3.12-slim + `requirements.txt`，启动 `uvicorn api:app`） |
| `groundedagent-web:dev` | `frontend/Dockerfile`（先用 pnpm 构建，再用 nginx 托管） |

`deploy/smoke.ps1`：用演示顾客账号登录、新建会话、问一个问题，打印每次模型调用和最终回复。compose 和 k8s 都用它来验证。

## 前置条件

- Docker Desktop 已启动（WSL2 后端）
- `kind`（`winget install Kubernetes.kind`）和 `kubectl`（Docker Desktop 自带）
- 仓库根目录有 `.env`（已被 git 忽略），从 `.env.example` 复制后修改。百炼的写法：
  ```
  LLM_PROVIDER=deepseek
  DEEPSEEK_BASE_URL=https://dashscope.aliyuncs.com/compatible-mode/v1
  DEEPSEEK_MODEL=qwen-plus
  DEEPSEEK_API_KEY=<你的百炼 key>
  ```
  - 国际站把地址换成 `https://dashscope-intl.aliyuncs.com/compatible-mode/v1`。
  - 要用商业版模型（`qwen-plus`、`qwen-turbo`），不要用开源的 `qwen3-*`：后者非流式调用时要求传百炼自己的 `enable_thinking=false`，而代码不会发这个参数。
- 可选：宿主机装了 Ollama 并拉取 `bge-m3`（`ollama pull bge-m3`），用于向量检索。Ollama 保持默认监听 `127.0.0.1` 即可：Docker Desktop 会把 `host.docker.internal` 转发到宿主机本地回环，kind 里的 Pod 也能访问。

## 部署

在仓库根目录执行：

```powershell
# 1. 建集群（只需一次）
kind create cluster --config k8s/kind/cluster.yaml     # 会把 kubectl context 切到 kind-groundedagent

# 2. 构建镜像
docker build -t groundedagent-api:dev .
docker build -t groundedagent-web:dev frontend

# 3. 把镜像导入 kind 节点（为什么不用 `kind load docker-image`，见文末"Windows 注意事项"）
New-Item -ItemType Directory -Force tmp/images | Out-Null
foreach ($img in 'groundedagent-api:dev','groundedagent-web:dev','postgres:16') {
  $tar = "tmp/images/" + ($img -replace '[:/]','_') + ".tar"
  docker save --platform linux/amd64 -o $tar $img
  kind load image-archive $tar --name groundedagent
}

# 4. 应用清单，用本地 .env 创建 key 的 Secret，等待就绪
kubectl apply -f k8s/
kubectl -n groundedagent create secret generic llm-dotenv --from-file=.env=.env
kubectl -n groundedagent rollout restart deploy/api        # api 若先于 Secret 启动，重启一次让它读到 key
kubectl -n groundedagent rollout status deploy/postgres
kubectl -n groundedagent rollout status deploy/api
kubectl -n groundedagent rollout status deploy/web
kubectl -n groundedagent get pods,svc,pvc
```

### 通过端口转发调用问答接口

```powershell
kubectl -n groundedagent port-forward svc/web 18080:80      # 保持这个窗口开着
.\deploy\smoke.ps1 -BaseUrl http://127.0.0.1:18080           # 在另一个窗口执行
```

- 浏览器打开 <http://127.0.0.1:18080> 就是前端页面。演示账号：`customer-a` / `demo-a-2026`、`customer-b` / `demo-b-2026`、`operator` / `operator-2026`。
- 想绕过 nginx 直接调 API：`kubectl -n groundedagent port-forward svc/api 18000:8000`，然后 `.\deploy\smoke.ps1 -BaseUrl http://127.0.0.1:18000`。

smoke 的输出示例（2026-12-14 实测，百炼 qwen-plus）：

```
[4/4] ask         ORD-2001 的物流到哪了？
      8.4s, model calls: 3
      - decision qwen-plus status=success finish=tool_calls tokens=3427
      - decision qwen-plus status=success finish=tool_calls tokens=4893
      - generation qwen-plus status=success finish= tokens=1719
----- reply (answer) -----
ORD-2001 的物流单 YT2001 已由圆通速递完成配送，当前状态为已签收，签收时间为 2026-11-11 16:40。
SMOKE OK
```

手动调用的写法：

```powershell
$base  = "http://127.0.0.1:18080"
$token = (Invoke-RestMethod -Method Post "$base/auth/login" -ContentType application/json `
          -Body '{"username":"customer-a","password":"demo-a-2026"}').access_token
$h     = @{ Authorization = "Bearer $token" }
$sid   = (Invoke-RestMethod -Method Post "$base/api/aftersales/sessions" -Headers $h).session_id
Invoke-RestMethod -Method Post "$base/api/aftersales/sessions/$sid/messages" -Headers $h `
  -ContentType "application/json; charset=utf-8" `
  -Body ([Text.Encoding]::UTF8.GetBytes('{"text":"ORD-1001 的内衣可以退吗？"}'))
```

Windows PowerShell 5.1 解析不带 charset 的响应时会按 Latin-1 解码，导致中文乱码；`deploy/smoke.ps1` 已经改为自己按 UTF-8 解码。

## 查看日志与排查

```powershell
kubectl -n groundedagent get pods -o wide
kubectl -n groundedagent logs -f deploy/api -c api          # 持续查看 API 日志
kubectl -n groundedagent logs deploy/api -c wait-for-postgres   # init 容器日志
kubectl -n groundedagent logs deploy/api -c api --previous  # 上一个崩溃容器的日志
kubectl -n groundedagent logs -f deploy/web                 # nginx 访问日志
kubectl -n groundedagent logs deploy/postgres
kubectl -n groundedagent describe pod -l app=api            # 事件：拉镜像、探针、挂卷
kubectl -n groundedagent get events --sort-by=.lastTimestamp
kubectl -n groundedagent exec -it deploy/api -c api -- sh   # 进入 API 容器
# Pod 实际读到的模型配置（不会打印 key）
kubectl -n groundedagent exec deploy/api -c api -- python -c "import llm_provider as p; print(p.load_config().public_dict())"
```

常见问题：

| 现象 | 原因 / 处理 |
|---|---|
| `groundedagent-*` 镜像 `ErrImagePull` / `ImagePullBackOff` | 节点里没有这个镜像，重做部署第 3 步。可以用 `docker exec groundedagent-control-plane crictl images` 查看节点里的镜像。 |
| 回复 `llm_unavailable` 或 `LLMConfigError` | 用上面的命令看 Pod 读到的模型配置，应当显示 `api_key_set: True`。不是的话，说明 Secret `llm-dotenv` 没建，建好后重启 api。trace 里出现 HTTP 401 说明 key 不对。 |
| 想知道是哪个模型回答的 | `deploy/smoke.ps1` 会打印每次模型调用的 `model_reported`、状态和 token 数。 |
| api 一直停在 `Init:0/1` | PostgreSQL 没就绪，看 `logs deploy/postgres`。 |

## 滚动更新

改代码后：打新标签 → 导入 kind → 把 Deployment 指向新镜像。

```powershell
$tag = "v2"                                       # 必须是新标签：沿用 :dev 不会触发滚动
docker build -t groundedagent-api:$tag .
docker save --platform linux/amd64 -o tmp/images/api_$tag.tar groundedagent-api:$tag
kind load image-archive tmp/images/api_$tag.tar --name groundedagent

kubectl -n groundedagent set image deploy/api api=groundedagent-api:$tag
# 在 set image 之后再记录变更原因（顺序反了会把旧版本也标上）
kubectl -n groundedagent annotate deploy/api kubernetes.io/change-cause="api -> $tag" --overwrite
kubectl -n groundedagent rollout status deploy/api
kubectl -n groundedagent rollout history deploy/api
kubectl -n groundedagent rollout undo deploy/api              # 回滚到上一个版本
kubectl -n groundedagent rollout undo deploy/api --to-revision=2   # 或者回滚到指定版本
```

也可以直接改 `40-api.yaml` 里的 `image:`，然后 `kubectl apply -f k8s/40-api.yaml`。用 git 管理清单时更推荐这种方式：`rollout undo` 不会更新 `kubectl apply` 记录的配置，执行时会打印警告，回滚后最好把 YAML 也改回去。

只改配置（ConfigMap / Secret）时，运行中的 Pod 不会自动读取新值，应用后要重启：

```powershell
kubectl apply -f k8s/10-configmap.yaml
kubectl -n groundedagent rollout restart deploy/api

# .env 里换了 key 或模型 -> 重建 Secret，再重启
kubectl -n groundedagent create secret generic llm-dotenv --from-file=.env=.env --dry-run=client -o yaml | kubectl apply -f -
kubectl -n groundedagent rollout restart deploy/api
```

**api 故意只跑 1 个副本，滚动更新参数是 `maxSurge: 0, maxUnavailable: 1`**：先停旧 Pod 再起新 Pod，中间有几秒不可用。原因是会话、LangGraph checkpoint 和用户表都是 `api-data` PVC 上的 SQLite 文件，而代码只支持单进程（项目 README 写明"多进程或多实例"不在保证范围内）。**不要把 api 扩到 1 个以上。** web 是无状态的，用默认的零停机滚动更新。

### 演练记录（2026-12-14）

用同一份代码打了 `v2` 标签，完整走了一遍更新和回滚：

| 步骤 | 结果 |
|---|---|
| `set image ... api=groundedagent-api:v2` | `rollout status` 7.6 秒完成，新 Pod 镜像为 `groundedagent-api:v2` |
| 更新后问答（`customer-b` 问 ORD-2001 物流） | 正常，8.4 秒，回答见上面的 smoke 示例 |
| `rollout undo deploy/api` | 回到 `groundedagent-api:dev`；打印了上面提到的 last-applied 警告 |
| 数据是否保留 | 更新前创建的会话在两次换 Pod 后仍能读到（HTTP 200，`status=OPEN`，2 条消息），说明 PVC 上的 SQLite 数据没丢 |

## 配置项一览

| 变量 | 位置 | 含义 |
|---|---|---|
| `LLM_PROVIDER`、`LLM_TIMEOUT` | ConfigMap | `deepseek`（OpenAI 兼容接口，这里是百炼）或 `ollama` |
| `DEEPSEEK_BASE_URL`、`DEEPSEEK_MODEL` | ConfigMap | 接口地址和模型名（`qwen-plus`） |
| `LLM_DOTENV` | ConfigMap | 挂载进来的 `.env` 路径，里面有 `DEEPSEEK_API_KEY` |
| `DEEPSEEK_API_KEY` | Secret `llm-dotenv`（文件形式） | 大模型 API key，只从 `.env` 文件读 |
| `OLLAMA_BASE_URL`、`OLLAMA_CHAT_MODEL` | ConfigMap | 只在 `LLM_PROVIDER=ollama` 时使用 |
| `AFTERSALES_KB_OLLAMA_URL` | ConfigMap | 知识库向量检索（bge-m3）用的 Ollama 地址；连不上就退回 BM25 |
| `AFTERSALES_DATA_DIR`、`AFTERSALES_KB_EMBED_CACHE` | ConfigMap | PVC 上的 SQLite 数据目录和向量缓存 |
| `JWT_SECRET` | Secret `app-secret` | 登录 token 签名密钥 |
| `AFTERSALES_DB_URL`、`POSTGRES_*` | Secret `app-secret` | PostgreSQL 连接串和初始化参数 |

除了 key 之外，所有配置都是**环境变量优先于 `.env` 文件**。所以模型提供方和模型名以 ConfigMap 为准，即使挂进来的 `.env` 里写的不一样。改用 DeepSeek 官方：ConfigMap 里设 `DEEPSEEK_BASE_URL=https://api.deepseek.com`、`DEEPSEEK_MODEL=deepseek-flash`，Secret 里放 DeepSeek 的 key。

## Windows 注意事项（这次部署时实际遇到的）

- **`kind load docker-image` 失败**，报 `ctr: content digest ...: not found`。原因是 Docker Desktop 的 containerd 镜像存储里保留了多平台和 attestation 清单，`ctr import --all-platforms` 解析不了。解决：用 `docker save --platform linux/amd64` 导出单平台 tar，再 `kind load image-archive`（部署第 3 步）。
- **55432 端口绑定失败**（`access permissions`）：Windows 把 55400–55499 保留给了 WinNAT/Hyper-V。用 `netsh int ipv4 show excludedportrange protocol=tcp` 查看保留段。这只影响 docker compose（k8s 不对外暴露端口）：在 `.env` 里写 `AFTERSALES_PG_PORT=15432`。
- **`.ps1` 文件里的中文**必须保存为**带 BOM 的 UTF-8**，否则 Windows PowerShell 5.1 会按 GBK 读，发出去的问题是乱码。
- **Docker Desktop 启动时崩溃**，报 `remove ...\docker-secrets-engine\engine.sock: The file cannot be accessed by the system`：退出 Docker Desktop，删除 `%LOCALAPPDATA%\docker-secrets-engine\engine.sock`（或整个文件夹）后重新打开。**不要点 "Reset to factory defaults"**，它会清空所有镜像和数据卷。
- Ollama 桌面应用用的是它自己 **Settings → Model location** 里的模型目录，会忽略用户环境变量 `OLLAMA_MODELS`。实际用的目录可以在 `%LOCALAPPDATA%\Ollama\server.log` 里查到。

## 清理

```powershell
kubectl delete namespace groundedagent       # 删除应用和数据（含 PVC）
kind delete cluster --name groundedagent     # 删除整个集群
```

## Docker Compose（不用 k8s）

api 服务需要仓库根目录有 `./.env`（见前置条件）：它以只读方式挂到 `/run/secrets/llm.env`，compose 也会从里面读取 `LLM_PROVIDER`、`DEEPSEEK_BASE_URL`、`DEEPSEEK_MODEL`。55432 端口被保留时，在 `.env` 里加 `AFTERSALES_PG_PORT=15432`（见上文）。

```powershell
docker compose up -d --build --wait                 # postgres + api + web
.\deploy\smoke.ps1                                  # 直接调 API（:8000）
.\deploy\smoke.ps1 -BaseUrl http://127.0.0.1:8080   # 经过 nginx
docker compose logs -f api
docker compose down                                 # 加 -v 会连数据卷一起删

docker compose up -d postgres                       # 只起 PostgreSQL（本地 venv 跑 API 时用）
```
