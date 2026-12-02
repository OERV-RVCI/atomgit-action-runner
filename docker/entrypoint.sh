#!/bin/bash
# ------------------------------------------------------------------
# Octopus Runner 容器启动脚本
# 复刻原 install-octopus-runner.sh 中 install_octopus_runner 的启动逻辑,
# 以环境变量注入注册参数,替代 systemd 服务形态。
# java 通过 exec 成为容器 PID 1,docker stop / k8s termination 可优雅停止。
# ------------------------------------------------------------------
set -euo pipefail

RUNNER_HOME="${RUNNER_HOME:-/opt/runner}"
WORK_DIR="${WORK_DIR:-${RUNNER_HOME}}"
LOG_DIR="${WORK_DIR}/runner/log"

# ---------- root 阶段:准备 WORK_DIR 后降权为 runner 用户 ----------
# jar 与证书固定在镜像的 ${RUNNER_HOME}/runner/ 下;token 签发的 WORK_DIR
# 可能是其他路径(如 /opt/runner_<id>),以 root 创建目录并软链 jar/证书,
# 再以 runner 用户重新执行自身。
if [ "$(id -u)" = "0" ]; then
  mkdir -p "${WORK_DIR}/runner/log"
  if [ "${WORK_DIR}" != "${RUNNER_HOME}" ]; then
    ln -sfn "${RUNNER_HOME}/runner/octopus-runner-listener.jar" "${WORK_DIR}/runner/octopus-runner-listener.jar"
    ln -sfn "${RUNNER_HOME}/runner/certificates" "${WORK_DIR}/runner/certificates"
  fi
  chown -R runner:runner "${WORK_DIR}" 2>/dev/null || true
  exec runuser -u runner -- "$0" "$@"
fi

# 必填参数检查放在降权之后,确保报错时也是以 runner 身份运行
# ---------- 必填参数检查 ----------
missing=0
for var in RUNNER_NAME RUNNER_GROUP_ID RUNNER_GROUP_NAME RUNNER_ACCESS_TOKEN GRPC_URL; do
  if [ -z "${!var:-}" ]; then
    echo "[ERROR] Missing required environment variable: ${var}" >&2
    missing=1
  fi
done
if [ "${missing}" -ne 0 ]; then
  cat >&2 <<'USAGE'
Required env vars:
  RUNNER_NAME          runner name                          (orig -n)
  RUNNER_GROUP_ID      runner group id (32 hex chars)       (orig -g)
  RUNNER_GROUP_NAME    runner group name                    (orig -8)
  RUNNER_ACCESS_TOKEN  runner access token (JWT)            (orig -5)
  GRPC_URL             server grpc url                      (orig -7)
Optional env vars:
  EXTRA_LABELS            extra labels, base64 JSON        (orig -e)
  CLUSTER_RESOURCE_TYPE   self-hosted | dedicate-hosted    (orig -6, default self-hosted)
  WORK_DIR                working directory                (default /opt/runner)
  JAVA_XMS / JAVA_XMX     heap size                        (default 1024m / 2048m)
  EXTRA_JVM_ARGS          additional JVM args
USAGE
  exit 1
fi

# ---------- 可选参数默认值 ----------
CLUSTER_RESOURCE_TYPE="${CLUSTER_RESOURCE_TYPE:-self-hosted}"
JAVA_XMS="${JAVA_XMS:-1024m}"
JAVA_XMX="${JAVA_XMX:-2048m}"

# WORK_DIR 已在 root 阶段创建,此处仅需确保 log 目录存在
mkdir -p "${LOG_DIR}" 2>/dev/null || true

# ---------- JVM 参数(与原脚本一致) ----------
JVM_ARGS=(
  "-Xms${JAVA_XMS}" "-Xmx${JAVA_XMX}"
  "-XX:MaxMetaspaceSize=256m" "-XX:MetaspaceSize=256m" "-XX:MaxDirectMemorySize=1000m"
  "-Dlog.home=${LOG_DIR}"
  --add-opens java.base/java.util=ALL-UNNAMED
  --add-opens java.base/java.lang=ALL-UNNAMED
  --add-opens java.base/java.lang.reflect=ALL-UNNAMED
  --add-opens java.base/java.io=ALL-UNNAMED
  --add-opens java.base/java.math=ALL-UNNAMED
  --add-opens java.base/java.net=ALL-UNNAMED
  --add-opens java.base/java.nio=ALL-UNNAMED
  --add-opens java.base/java.security=ALL-UNNAMED
  --add-opens java.base/java.text=ALL-UNNAMED
  --add-opens java.base/java.time=ALL-UNNAMED
  --add-opens java.base/jdk.internal.access=ALL-UNNAMED
  --add-opens java.base/jdk.internal.misc=ALL-UNNAMED
  --add-opens java.desktop/java.awt.font=ALL-UNNAMED
  --add-opens java.base/sun.nio.ch=ALL-UNNAMED
  --add-opens java.base/sun.security.x509=ALL-UNNAMED
  --add-opens java.base/sun.security.util=ALL-UNNAMED
  --add-opens java.base/javax.crypto=ALL-UNNAMED
  --add-opens java.base/sun.security.pkcs=ALL-UNNAMED
)
[ -n "${EXTRA_JVM_ARGS:-}" ] && JVM_ARGS+=(${EXTRA_JVM_ARGS})

# ---------- 业务参数(与原脚本 install_octopus_runner 一致) ----------
# extra-config 基于镜像内已预装 git/jdk、且无 systemd 的事实恒定:
#   auto_install_git/jdk=false (镜像已装), auto_install_docker=false, register_service=false
EXTRA_CONFIG=$(printf '{"auto_install_docker":false,"auto_install_git":false,"auto_install_jdk":false,"register_service":false}' | base64 -w 0)

MAIN_ARGS=(
  --url "${GRPC_URL}"
  --labels "${CLUSTER_RESOURCE_TYPE},${RUNNER_GROUP_NAME}"
  --only-match-labels --ssl
  --access-token "${RUNNER_ACCESS_TOKEN}"
  --resource-type VM
  --push-mode
  --group-id "${RUNNER_GROUP_ID}"
  --work-dir "${WORK_DIR}"
  --extra-config "${EXTRA_CONFIG}"
)
[ -n "${EXTRA_LABELS:-}" ] && MAIN_ARGS+=(--extra-labels "${EXTRA_LABELS}")

echo "[INFO] Starting octopus runner: name=${RUNNER_NAME} group=${RUNNER_GROUP_NAME} work-dir=${WORK_DIR}"
cd "${WORK_DIR}/runner"
exec java "${JVM_ARGS[@]}" -jar octopus-runner-listener.jar "${MAIN_ARGS[@]}"
