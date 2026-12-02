# Octopus Runner 容器化部署(riscv64)

将 GitCode 云原生流水线的 Octopus Runner 容器化,运行在
`openEuler 24.03 LTS SP4 (riscv64 rva23)` 基础镜像上,**无 systemd,
适配 docker / k8s 环境**,并提供 GitHub Actions 镜像构建流水线。

- 基础镜像:`hub-harbor.oepkgs.net/oerv-ci/openeuler-24.03-lts-sp4-riscv64-rva23:latest`(linux/riscv64)
- 产物镜像:`hub-harbor.oepkgs.net/oerv-ci/atomgit-action-runner:<tag>`
- 预装:git、JDK17、nodejs(riscv64 原生)、unzip
- 运行方式:非 root 用户,`exec java` 作为容器 PID 1,由 `--restart` / k8s restartPolicy 替代 systemd 守护

## 文件说明

| 文件 | 职责 |
|---|---|
| `docker/Dockerfile` | 构建期:安装 git/JDK17/nodejs/unzip,下载 runner jar + 平台证书(**不注册、不启动**) |
| `docker/entrypoint.sh` | 运行期:从环境变量读取注册参数,按官方脚本逻辑拼装 `java -jar octopus-runner-listener.jar` 并启动 |
| `scripts/install-octopus-runner.sh` | 官方安装脚本原样留档(2026-12-01 从 OBS `latest` 抓取),官方更新后可 `diff scripts/install-octopus-runner.sh <新版>` 对照变化 |
| `.github/workflows/build-runner-image.yml` | GitHub Actions:buildx 构建 `linux/riscv64` 并推送 Harbor |

## 一、原安装脚本分析摘要

官方安装脚本 `install-octopus-runner.sh` 的一次性安装流程:

```
环境校验(root / unzip / git / docker / JDK17+)     ← -c/-d/-j false 时三项必须已存在
  → 下载 octopus-runner-<version>.zip(sha256 校验)+ trusted.crt
  → jar 放入 <work_dir>/runner/,证书放入 <work_dir>/runner/certificates/
  → 下载 node16/18/24 到 <work_dir>/runner/externals/
  → 拼装 java 启动命令(-o true 时注册 systemd 服务)→ 后台启动
```

### 原命令参数与容器环境变量对照

| 原参数 | 含义 | 容器环境变量 |
|---|---|---|
| `-n` | Runner 名称 | `RUNNER_NAME` |
| `-g` | Runner 组 ID(32 位十六进制) | `RUNNER_GROUP_ID` |
| `-8` | Runner 组名称 | `RUNNER_GROUP_NAME` |
| `-5` | Runner 接入 token(JWT) | `RUNNER_ACCESS_TOKEN` |
| `-7` | gRPC 服务地址 | `GRPC_URL` |
| `-6` | 资源类型 | `CLUSTER_RESOURCE_TYPE`(默认 `self-hosted`) |
| `-e` | 额外标签(base64 JSON) | `EXTRA_LABELS` |
| `-w` | 工作目录 | `WORK_DIR`(默认 `/opt/runner`) |
| `-h` | OBS 域名 | 构建期 `--build-arg OBS_DOMAIN`(已固化) |
| `-o` | 注册 systemd 服务 | **不适用**,容器内恒为 false |
| `-c/-j/-d` | 自动装 git/jdk/docker | **不适用**,镜像已预装,extra-config 恒为 false |
| `-r/-l/-a` | region / APIG 网关模式 | 未使用(走 `-7` gRPC 直连模式) |

### 容器化的两个关键发现

1. **官方脚本不能直接用于镜像构建**:`install_octopus_runner` 会在构建期直接启动
   runner 并等待进程出现(`-o true` 依赖 systemd),且 `check_docker` 在镜像内无
   docker 时直接退出。因此镜像只复刻"下载 + sha256 校验 + 解压 + 证书"四步,
   注册与启动交给 entrypoint。
2. **OBS 上的 node 包不兼容 riscv64(实测)**:脚本按 `uname -m` 分支,`riscv64`
   会落入 x86 分支下载 `node16.zip` 等,实测其中 `bin/node` 的 ELF 头为
   `EM_X86_64`,无法在 riscv64 上运行。镜像内改用 `dnf install nodejs`
   (openEuler riscv64 原生源)。runner jar 本身为 Java,跨架构无影响。

## 二、镜像构建(GitHub Actions)

### 触发

- push 到 `main` 或 `dev`,且修改了 `docker/**`、`scripts/**` 或本 workflow
- 手动:`Actions → build-runner-image → Run workflow`(无需输入参数)

### 所需仓库配置(Settings → Secrets and variables → Actions)

| 类型 | 名称 | 说明 |
|---|---|---|
| Variables | `DOCKERHUB_OEPKGS_OERVCI_USERNAME` | Harbor 用户名 |
| Secrets | `DOCKERHUB_OEPKGS_OERVCI_TOKEN` | Harbor 密码/token(需有 `oerv-ci` 项目 push 权限) |

### 产物 tag

### 产物 tag

| 分支 | 产物 tag |
|---|---|
| `main` | `latest`(正式)、`main-<UTC时间戳>`(追踪,如 `main-20261202-032455`) |
| `dev` | `dev`(测试)、`dev-<UTC时间戳>` |

- 正式使用拉 `latest`,测试验证拉 `dev`;时间戳 tag 用于追踪和回滚历史版本
- dev 上验证通过合入 main 后,main 的构建会把 `latest` 更新为正式版本

### 构建注意

- GitHub 官方 runner 为 x86_64,通过 QEMU 模拟 riscv64 构建,`dnf install`
  环节较慢(约 30~60 分钟);仓库若有 riscv64 自托管 runner,把
  `runs-on: ubuntu-latest` 改为对应 labels 即可原生构建提速。
- 构建缓存走 GHA cache(`cache-from/to: type=gha`)。

## 三、容器启动

### 方式 1:docker run

```bash
docker run -d --name octopus-runner \
  --restart unless-stopped \
  -e RUNNER_NAME=openeuler-riscv64-rva23 \
  -e RUNNER_GROUP_ID=387c960365fd45f4a5d554f36075b8bf \
  -e RUNNER_GROUP_NAME=8678394 \
  -e RUNNER_ACCESS_TOKEN="eyJhbGciOiJIUzI1NiJ9...." \
  -e GRPC_URL=http://runner-gitcode.codearts.cn-north-4.myhuaweicloud.com:8001 \
  -e EXTRA_LABELS="W3sibGFiZWxfbmFtZSI6..." \
  hub-harbor.oepkgs.net/oerv-ci/atomgit-action-runner:latest
```

### 方式 2:docker compose

```yaml
services:
  octopus-runner:
    image: hub-harbor.oepkgs.net/oerv-ci/atomgit-action-runner:latest
    container_name: octopus-runner
    restart: unless-stopped
    environment:
      RUNNER_NAME: openeuler-riscv64-rva23
      RUNNER_GROUP_ID: "387c960365fd45f4a5d554f36075b8bf"
      RUNNER_GROUP_NAME: "8678394"
      RUNNER_ACCESS_TOKEN: "eyJhbGciOiJIUzI1NiJ9...."   # 建议放 .env 文件
      GRPC_URL: http://runner-gitcode.codearts.cn-north-4.myhuaweicloud.com:8001
      EXTRA_LABELS: "W3sibGFiZWxfbmFtZSI6..."
    volumes:
      - runner-log:/opt/runner/runner/log    # 日志持久化(可选)
volumes:
  runner-log:
```

> **WORK_DIR 对齐提醒**:JWT token 的 payload 中签发了 `work_dir` 和 `name`
> (解码 payload 第二段可见)。若平台校验 token 内信息与实际启动参数一致,
> 需显式传 `-e WORK_DIR=<token 中的路径>`。

### 方式 3:k8s Deployment

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: octopus-runner
  namespace: default          # 与平台纳管集群时填写的 namespace 一致
spec:
  replicas: 1
  selector:
    matchLabels: { app: octopus-runner }
  template:
    metadata:
      labels: { app: octopus-runner }
    spec:
      imagePullSecrets:
      - name: harbor-secret
      containers:
      - name: runner
        image: hub-harbor.oepkgs.net/oerv-ci/atomgit-action-runner:latest
        env:
        - { name: RUNNER_NAME,         value: openeuler-riscv64-rva23 }
        - { name: RUNNER_GROUP_ID,     value: "387c960365fd45f4a5d554f36075b8bf" }
        - { name: RUNNER_GROUP_NAME,   value: "8678394" }
        - { name: GRPC_URL,            value: "http://runner-gitcode.codearts.cn-north-4.myhuaweicloud.com:8001" }
        - { name: EXTRA_LABELS,        value: "W3sibGFiZWxfbmFtZSI6..." }
        - name: RUNNER_ACCESS_TOKEN
          valueFrom:
            secretKeyRef: { name: runner-token, key: token }
```

配套资源:

```bash
# Harbor 拉取凭证
kubectl create secret docker-registry harbor-secret \
  --docker-server=hub-harbor.oepkgs.net \
  --docker-username=<用户名> --docker-password=<密码>

# Runner token
kubectl create secret generic runner-token --from-literal=token="eyJhbGciOiJIUzI1NiJ9...."
```

## 四、k3s 测试集群搭建与平台纳管

### 安装 k3s

```bash
curl -sfL https://get.k3s.io | sh -s - --write-kubeconfig-mode 644
kubectl get nodes    # 期望 Ready
```

### 获取 kubeconfig 与集群 URL

```bash
# 凭证文件(证书+私钥全在其中,按管理员密码对待)
cat /etc/rancher/k3s/k3s.yaml

# 对外提供时,把 server 从 127.0.0.1 改为外部可达地址
sed 's|https://127.0.0.1:6443|https://<公网IP>:<映射端口>|' \
  /etc/rancher/k3s/k3s.yaml | base64 -w 0   # base64 内容交给平台/Secrets
```

### 外网映射(k3s 侧)

1. 若用公网 IP / 域名访问,证书 SAN 必须包含该地址,安装时带上:

   ```bash
   curl -sfL https://get.k3s.io | sh -s - server --write-kubeconfig-mode 644 \
     --tls-san <公网IP或域名>
   ```

2. 防火墙放行 `6443`(或映射端口):

   ```bash
   firewall-cmd --add-port=6443/tcp --permanent && firewall-cmd --reload
   ```

3. 连通性验证(匿名 401 即网络已通):

   ```bash
   curl -k https://<公网IP>:<端口>/version    # 期望 401 Unauthorized
   ```

### 平台纳管三项检查

| 检查项 | 要求 |
|---|---|
| URL | 平台服务器可访问(**私网地址平台路由不到,必须公网可达**) |
| kubeconfig | `server` 字段 = 平台可达地址;证书 SAN 包含该地址;base64 内容完整 |
| namespace | 已创建(`kubectl create ns <名称>`),凭证在该 ns 有权限 |

### 卸载 k3s

```bash
/usr/local/bin/k3s-uninstall.sh        # server
/usr/local/bin/k3s-agent-uninstall.sh  # agent
```

## 五、验证与故障排查

### 启动后验证

```bash
docker ps | grep octopus-runner          # 容器在跑
docker logs octopus-runner               # [INFO] Starting octopus runner: ...
docker exec octopus-runner \
  tail -f /opt/runner/runner/log/SchedulerRunnerListener.log   # runner 运行日志
# 平台侧:Runner 列表出现该名称且状态在线
```

### 常见问题

| 现象 | 原因 |
|---|---|
| `Missing required environment variable: XXX` | 环境变量没传全 |
| 连 GRPC_URL `connection refused`/超时 | 网络不通,检查出口/代理 |
| `Unauthorized` / 401 | token 无效,或与组 ID/组名称不配套 |
| `Invalid runner name/group` | 名称或组 ID 格式不合法 |
| 平台纳管"初始化失败" | 按上表"纳管三项检查"逐项核对;常见是 URL 私网不可达或证书 SAN 缺失 |
| `x509: cannot validate certificate` | k3s 证书无该地址 SAN,加 `--tls-san` 重新生成 |

## 六、安全注意事项

1. `RUNNER_ACCESS_TOKEN` 等于密码:可凭它伪装 runner 接入 Runner 组、领取任务
   (任务内容含代码与环境变量)。泄露后到平台重置组 token。
2. kubeconfig 是集群管理员凭证,不要明文入库/入日志;给 CI 用建议换成受限
   ServiceAccount + RoleBinding,而不是 admin kubeconfig。
3. token / kubeconfig 一律走 GitHub Secrets 或 k8s Secret,不要写进 compose
   提交到仓库(可用 `.env` + `.gitignore`)。
