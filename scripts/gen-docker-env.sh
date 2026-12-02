#!/bin/bash
# ==================================================================
# gen-docker-env.sh —— Octopus Runner 安装命令 → 容器环境变量转换器
#
# 用途:解析官方 install-octopus-runner.sh 的安装命令/参数,
#       输出 docker run / docker-compose / k8s 所需的环境变量配置。
#
# 用法:
#   1) 整条安装命令(控制台复制原样传入):
#      ./gen-docker-env.sh 'export RUNNER_INSTALL_URL=...;bash install-octopus-runner.sh -o true ...'
#   2) 仅安装脚本参数:
#      ./gen-docker-env.sh -o true -d false -g xxx -n xxx -5 eyJ...
#   3) 文件导入(控制台保存的命令文件):
#      ./gen-docker-env.sh -f install-runner.sh
#      ./gen-docker-env.sh install-runner.sh
#
# 环境变量覆盖:
#   IMAGE=<镜像:tag>       输出中使用的镜像,默认 dev tag
#   PLATFORM=<os/arch>    镜像平台,默认 linux/riscv64(镜像仅提供 riscv64)
# ==================================================================
set -euo pipefail

IMAGE="${IMAGE:-hub-harbor.oepkgs.net/oerv-ci/atomgit-action-runner:dev}"
PLATFORM="${PLATFORM:-linux/riscv64}"

# ---------- 颜色 ----------
if [ -t 1 ]; then
  C_G=$'\e[32m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_B=$'\e[36m'; C_0=$'\e[0m'
else
  C_G=""; C_Y=""; C_R=""; C_B=""; C_0=""
fi
ok()   { echo "  ${C_G}✅ $*${C_0}"; }
warn() { echo "  ${C_Y}⚠️  $*${C_0}"; }
err()  { echo "  ${C_R}❌ $*${C_0}"; }
info() { echo "  ${C_B}$*${C_0}"; }
line() { echo "--------------------------------------------------------------"; }
sect() { echo ""; echo "=============================================================="; echo " $*"; echo "=============================================================="; }

usage() {
  sed -n '3,25p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}
die() { err "$@"; exit 1; }

# ---------- base64/JWT 解码(纯 bash 实现,无 jq 依赖) ----------
pad_b64() {
  local s="$1" m
  s=$(echo "$s" | tr -d '[:space:]')            # 去空白
  s=$(echo "$s" | tr '_-' '/+')                 # base64url → 标准 base64(转换而非删除)
  m=$(( ${#s} % 4 ))
  case $m in
    2) s="${s}==" ;;
    3) s="${s}=" ;;
  esac
  echo "$s"
}
b64d()        { pad_b64 "$1" | base64 -d 2>/dev/null || true; }
jwt_payload() { echo "$1" | awk -F. '{print $2}'; }
# json_get <json> <key> —— 提取字符串字段值;无匹配时返回空且退出码为 0
json_get() {
  echo "$1" | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p"
}

# ---------- 输入归一化 ----------
[ $# -eq 0 ] && { usage; }
[ "$1" = "--help" ] && { usage; }

INPUT=""
if [ "$1" = "-f" ]; then
  shift
  [ $# -ge 1 ] || die "-f 需要指定文件路径"
  [ -f "$1" ] || die "文件不存在: $1"
  INPUT=$(sed 's/\\$//' "$1" | tr '\n' ' ')     # 兼容 \ 续行
  shift
elif [ $# -eq 1 ] && [ -f "$1" ]; then
  INPUT=$(sed 's/\\$//' "$1" | tr '\n' ' ')
  shift
else
  INPUT="$*"
fi

# 定位 install-octopus-runner.sh 之后的参数段
# 注意:命令里可能先出现 RUNNER_INSTALL_FILE=install-octopus-runner.sh,
# 需用贪心匹配(##)取最后一次出现位置之后的内容
if [[ "$INPUT" == *install-octopus-runner.sh* ]]; then
  ARGS="${INPUT##*install-octopus-runner.sh}"
else
  ARGS="$INPUT"
fi
ARGS=$(echo "$ARGS" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
[ -n "$ARGS" ] || die "未在输入中找到安装参数。请传入完整安装命令、参数列表或命令文件。"

# ---------- getopts 解析(与官方脚本选项一致) ----------
OPT_NAME=""; OPT_GROUP_ID=""; OPT_GROUP_NAME=""; OPT_TOKEN=""
OPT_GRPC=""; OPT_RES_TYPE=""; OPT_LABELS=""; OPT_WORKDIR=""
OPT_OBS=""; OPT_REGION=""; OPT_APIG=""; OPT_A_TOKEN=""; OPT_IP=""
set -- $ARGS
while getopts 'a:h:r:g:l:n:w:o:d:c:j:e:5:6:7:8:9:' opt; do
  case $opt in
    n) OPT_NAME="$OPTARG" ;;
    g) OPT_GROUP_ID="$OPTARG" ;;
    8) OPT_GROUP_NAME="$OPTARG" ;;
    5) OPT_TOKEN="$OPTARG" ;;
    7) OPT_GRPC="$OPTARG" ;;
    6) OPT_RES_TYPE="$OPTARG" ;;
    e) OPT_LABELS="$OPTARG" ;;
    w) OPT_WORKDIR="$OPTARG" ;;
    h) OPT_OBS="$OPTARG" ;;
    r) OPT_REGION="$OPTARG" ;;
    l) OPT_APIG="$OPTARG" ;;
    a) OPT_A_TOKEN="$OPTARG" ;;
    9) OPT_IP="$OPTARG" ;;
    o|d|c|j) : ;;   # 容器内不适用,仅记录存在
    \?) die "未知选项 -$OPTARG" ;;
  esac
done

# ---------- token 解码与一致性检查 ----------
PAYLOAD=""; T_NAME=""; T_GID=""; T_WD=""
if [ -n "$OPT_TOKEN" ]; then
  PAYLOAD=$(b64d "$(jwt_payload "$OPT_TOKEN")")
  T_NAME=$(json_get "$PAYLOAD" "name")
  T_GID=$(json_get "$PAYLOAD" "runner_group_id")
  T_WD=$(json_get "$PAYLOAD" "work_dir")
fi

# work_dir 对齐:未显式传 -w 时采用 token 内的 work_dir
WORK_DIR_FINAL="${OPT_WORKDIR:-${T_WD:-/opt/runner}}"
WD_NOTE=""
if [ -z "$OPT_WORKDIR" ] && [ -n "$T_WD" ]; then
  WD_NOTE="WORK_DIR 未在安装命令中指定,已采用 token 内的 work_dir"
elif [ -n "$OPT_WORKDIR" ] && [ -n "$T_WD" ] && [ "$OPT_WORKDIR" != "$T_WD" ]; then
  WD_NOTE="命令行 -w (${OPT_WORKDIR}) 与 token.work_dir (${T_WD}) 不一致,若平台校验可能注册失败"
fi

# ---------- 输出 ----------
sect "Octopus Runner 安装命令 → 容器环境变量 转换结果"

sect "[1] 参数解析结果"
line
printf "  %-4s %-18s %-42s %s\n" "参数" "含义" "值" "容器环境变量"
printf "  %-4s %-18s %-42s %s\n" "-n" "runner_name" "$OPT_NAME" "RUNNER_NAME"
printf "  %-4s %-18s %-42s %s\n" "-g" "runner_group_id" "$OPT_GROUP_ID" "RUNNER_GROUP_ID"
printf "  %-4s %-18s %-42s %s\n" "-8" "runner_group_name" "$OPT_GROUP_NAME" "RUNNER_GROUP_NAME"
printf "  %-4s %-18s %-42s %s\n" "-5" "access_token" "$OPT_TOKEN" "RUNNER_ACCESS_TOKEN"
printf "  %-4s %-18s %-42s %s\n" "-7" "grpc_url" "$OPT_GRPC" "GRPC_URL"
printf "  %-4s %-18s %-42s %s\n" "-6" "resource_type" "${OPT_RES_TYPE:-self-hosted}" "CLUSTER_RESOURCE_TYPE"
printf "  %-4s %-18s %-42s %s\n" "-e" "extra_labels" "$OPT_LABELS" "EXTRA_LABELS"
printf "  %-4s %-18s %-42s %s\n" "-w" "work_dir" "$WORK_DIR_FINAL" "WORK_DIR"

sect "[2] EXTRA_LABELS 解码(base64 → JSON)"
line
if [ -n "$OPT_LABELS" ]; then
  b64d "$OPT_LABELS" | sed 's/^/  /'
else
  info "(未提供)"
fi

sect "[3] JWT token 解码(payload)"
line
if [ -n "$PAYLOAD" ]; then
  echo "$PAYLOAD" | sed 's/^/  /'
else
  info "(未提供 -5)"
fi

sect "[4] 一致性检查"
line
if [ -n "$T_NAME" ]; then
  if [ "$T_NAME" = "$OPT_NAME" ]; then ok "token.name      = $T_NAME    与 -n 一致"
  else err "token.name      = $T_NAME    与 -n (${OPT_NAME}) 不一致!"; fi
  if [ "$T_GID" = "$OPT_GROUP_ID" ]; then ok "token.group_id  = ${T_GID:0:10}...    与 -g 一致"
  else err "token.group_id  = $T_GID    与 -g (${OPT_GROUP_ID}) 不一致!"; fi
  if [ -z "$WD_NOTE" ]; then ok "token.work_dir  = $T_WD    与 -w 一致"
  else warn "$WD_NOTE"; fi
else
  warn "无 token 可比对"
fi

sect "[5] 参数校验"
line
if [[ "$OPT_GROUP_ID" =~ ^[A-Za-z0-9]{32}$ ]]; then
  ok "RUNNER_GROUP_ID 格式合法(32 位字母数字)"
else
  err "RUNNER_GROUP_ID 格式非法:应为 32 位字母数字(官方校验规则)"
fi
if [[ "$OPT_NAME" =~ ^[a-zA-Z0-9._-]{1,128}$ ]]; then
  ok "RUNNER_NAME 格式合法"
else
  err "RUNNER_NAME 格式非法:官方规则 ^[a-zA-Z0-9._-]{1,128}\$"
fi
for v in "RUNNER_NAME:$OPT_NAME" "RUNNER_GROUP_ID:$OPT_GROUP_ID" \
         "RUNNER_GROUP_NAME:$OPT_GROUP_NAME" "RUNNER_ACCESS_TOKEN:$OPT_TOKEN" "GRPC_URL:$OPT_GRPC"; do
  k="${v%%:*}"; val="${v#*:}"
  [ -z "$val" ] && err "缺少必填参数 $k"
done

echo ""
info "未使用的安装参数说明:"
echo "  -o true    注册 systemd 服务 → 容器内不适用,恒为 false"
echo "  -d false   自动装 docker     → 不适用,镜像内无 docker"
echo "  -c/-j false 自动装 git/jdk   → 镜像已预装,extra-config 恒为 false"
echo "  -h/-r      OBS 域名/region   → 已固化在镜像构建期"
echo "  -9/-l/-a   host ip/APIG 模式 → 当前 gRPC 直连模式未使用"

# ---------- docker run ----------
sect "[6] docker run 启动命令(可直接复制)"
line
echo "docker run -d --name octopus-runner \\"
echo "  --platform ${PLATFORM} \\"
echo "  --restart unless-stopped \\"
echo "  -e RUNNER_NAME=$OPT_NAME \\"
echo "  -e RUNNER_GROUP_ID=$OPT_GROUP_ID \\"
echo "  -e RUNNER_GROUP_NAME=$OPT_GROUP_NAME \\"
echo "  -e RUNNER_ACCESS_TOKEN=\"$OPT_TOKEN\" \\"
echo "  -e GRPC_URL=$OPT_GRPC \\"
echo "  -e CLUSTER_RESOURCE_TYPE=${OPT_RES_TYPE:-self-hosted} \\"
[ -n "$OPT_LABELS" ] && echo "  -e EXTRA_LABELS=\"$OPT_LABELS\" \\"
echo "  -e WORK_DIR=$WORK_DIR_FINAL \\"
echo "  $IMAGE"

# ---------- compose ----------
sect "[7] docker-compose.yml 片段"
line
echo "    platform: ${PLATFORM}"
echo "    environment:"
echo "      RUNNER_NAME: $OPT_NAME"
echo "      RUNNER_GROUP_ID: \"$OPT_GROUP_ID\""
echo "      RUNNER_GROUP_NAME: \"$OPT_GROUP_NAME\""
echo "      RUNNER_ACCESS_TOKEN: \"$OPT_TOKEN\""
echo "      GRPC_URL: $OPT_GRPC"
echo "      CLUSTER_RESOURCE_TYPE: ${OPT_RES_TYPE:-self-hosted}"
[ -n "$OPT_LABELS" ] && echo "      EXTRA_LABELS: \"$OPT_LABELS\""
echo "      WORK_DIR: $WORK_DIR_FINAL"

# ---------- k8s ----------
sect "[8] k8s env 片段"
line
echo "        # 镜像为 ${PLATFORM},需确保调度到对应架构节点(nodeSelector:"
echo "        #   kubernetes.io/arch: ${PLATFORM#*/} )"
echo "        env:"
echo "        - { name: RUNNER_NAME,           value: $OPT_NAME }"
echo "        - { name: RUNNER_GROUP_ID,       value: \"$OPT_GROUP_ID\" }"
echo "        - { name: RUNNER_GROUP_NAME,     value: \"$OPT_GROUP_NAME\" }"
echo "        - { name: GRPC_URL,              value: \"$OPT_GRPC\" }"
echo "        - { name: CLUSTER_RESOURCE_TYPE, value: ${OPT_RES_TYPE:-self-hosted} }"
[ -n "$OPT_LABELS" ] && echo "        - { name: EXTRA_LABELS,          value: \"$OPT_LABELS\" }"
echo "        - { name: WORK_DIR,              value: $WORK_DIR_FINAL }"
echo "        - name: RUNNER_ACCESS_TOKEN"
echo "          valueFrom:"
echo "            secretKeyRef: { name: runner-token, key: token }"

echo ""
info "提示:镜像可通过 IMAGE / PLATFORM 环境变量覆盖,如 IMAGE=hub-harbor.oepkgs.net/oerv-ci/atomgit-action-runner:latest $0 ..."
