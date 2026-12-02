#!/bin/bash -l
# 检测是否有Bash
is_bash=$(ps -p $$ | grep bash | wc -l)
if [ ${is_bash} -eq 0 ]; then
  echo "Please use bash to start runner, e.g. bash bin/$(basename $0)"
  exit 1
fi
# 写日志
function write_log() {
  msg="$1\n"
  printf "[$(date '+%Y-%m-%d %H:%M:%S')] $msg" | tee -a ${OCTOPUS_AGENT_LOG}
}

register_service="false"
# 执行选项
while getopts 'a:h:r:g:l:c:n:w:w:o:d:c:j:b:e:5:6:7:8:9:' opt; do
  case $opt in
  a)
    access_token="$OPTARG"
    ;;
  r)
    region_id="$OPTARG"
    ;;
  h)
    obs_domain_name="$OPTARG"
    ;;
  g)
    runner_group_id="$OPTARG"
    ;;
  n)
    runner_name="$OPTARG"
	  write_log "[INFO] runner_name: $runner_name"
    ;;
  w)
    work_dir="$OPTARG"
	  write_log "[INFO] work_dir: $work_dir"
    ;;
  l)
    apig_domain="$OPTARG"
    ;;
  o)
    register_service="$OPTARG"
    ;;
  d)
    install_docker="$OPTARG"
    ;;
  c)
    install_git="$OPTARG"
    ;;
  j)
    install_jdk="$OPTARG"
    ;;
  e)
    extra_labels="$OPTARG"
    ;;
  5)
    runner_access_token="$OPTARG"
    ;;
  6)
    cluster_resource_type="$OPTARG"
    ;;
  7)
    grpc_url="$OPTARG"
    ;;
  8)
    runner_group_name="$OPTARG"
    ;;
  9)
    ip="$OPTARG"
    ;;
  ?)
    echo -e "Usage: $(basename $0) -${opt}\n
    -h:    Runner obs domain name: Required\n
    -r:    cloud region id : Required\n
    -g:    Runner group: Required\n
    -n:    Runner name: Required\n
    -w:    Runner working directory: Required\n
    -l:    Apig domain: Required\n
    -a:    Selfed-hosted Runner access token: Optional\n
    -d:    enable auto need install docker: Optional\n
    -c:    enable auto need install git: Optional\n
    -j:    enable auto need install java: Optional\n
    -e:    extra labels: Optional\n
    -o:    whether to register as a service, default false: Optional\n
    -5:    runner access token(If ak sk is already set, the runner access token will be ignored.): Optional\n
    -6:    cluster resource type, self-hosted | dedicate-hosted: Optional\n
    -7:    server grpc url: Optional\n
    -8:    runner group name: Optional\n
    -9:    ip: host ip Optional"
    exit
    ;;
  esac
done

# 退出检查
function exit_check() {
  code=$1
  msg=$2
  if [[ "$code" != "0" ]]; then
    write_log "[ERROR] $msg"
    exit ${code}
  fi
}

# 下载功能
function download() {
  url=$1
  target=$2
  write_log "[INFO] Download url: ${url}"
  if [[ -f $(which curl) ]]; then
    curl -# -f -o ${target} -k ${url}
    exit_check $? "Download failed."
  else
    wget --no-check-certificate ${url} -O ${target}
    exit_check $? "Download failed."
  fi
}

# 检查Runner名称
function check_runner_name() {
  if [[ -z ${runner_name} ]]; then
    exit_check 1 "Empty runner name."
  else
    if [[ ! ${runner_name} =~ ^[a-zA-Z0-9._-]{1,128}$ ]]; then
      exit_check 1 "Invalid runner name."
    fi
  fi
}

# 检查Runner Group
function check_runner_group_id() {
  if [[ -z ${runner_group_id} ]]; then
    exit_check 1 "Empty runner group."
  else
    if [[ ! ${runner_group_id} =~ ^[A-Za-z0-9]{32}$ ]]; then
      exit_check 1 "Invalid runner group."
    fi
  fi
}


# 检查接入Token
function check_access_token() {
  if [[ -z ${access_token} && -z ${runner_access_token} ]]; then
    exit_check 1 "Empty access token."
  fi
}

# 检查执行用户
function check_user_permission() {
  USER=$(whoami)
  # 用户必须是root
  if [[ ${USER} != "root" ]]; then
    exit_check 1 "User [${USER}] is not root, please use root to start runner."
  fi
}

# 检查工作目录
function check_workdir() {
  if [[ -z ${work_dir} ]]; then
    exit_check 1 "Empty runner working directory."
  fi
  if [[ ! -d ${work_dir} ]]; then
    # 工作目录不存在，则创建目录
    write_log "[WARN] Runner working directory not exist, now create it."
    # 创建目录
    mkdir -p ${work_dir}/runner/externals
  fi
}

function check_mem_config() {
  JAVA_START_HEAP="-Xms1024m"
  JAVA_MAX_HEAP="-Xmx2048m"
}

# 检查unzip程序安装
function check_unzip() {
  UNZIP_PATH=$(which unzip)
  if [[ $? -ne 0 || -z ${UNZIP_PATH} ]]; then
    write_log "[INFO] Install unzip automatically....."
    if [[ -z ${OS_OPENSUSE} ]]; then
        yum -y install unzip
    else
        zypper install -y unzip
    fi
    if [[ $? -ne 0 ]]; then
      apt-get install unzip
      if [[ $? -ne 0 ]]; then
        exit_check 1 "Command [ yum -y install unzip | apt-get install unzip] failed, please install unzip."
      fi
    fi
    UNZIP_PATH=$(which unzip)
    if [[ $? -ne 0 || -z ${UNZIP_PATH} ]]; then
      exit_check 1 "Command [ yum -y install unzip | apt-get install unzip ] failed,  please install unzip."
    fi
  fi
}

# 检查JRE
function check_jre() {
  source /etc/profile
  # 检查当前是否已安装JDK以及是否为JDK17+
  if command -v java >/dev/null 2>&1; then
    java_version=$(java -version 2>&1 | head -1 | cut -d'"' -f2)
    write_log "[INFO] Current Java version: ${java_version}"
    # 检查是否为JDK17+
    if [ "$(printf '%s\n' "17" "$java_version" | sort -V | head -n1)" = "17" ]; then
      write_log "[INFO] JDK17+ is already installed, using current version."
      is_jre_8=false
      return
    else
      write_log "[INFO] Current Java version is not JDK17+"
    fi
  else
    write_log "[INFO] No Java installation found, will install JDK17."
  fi
  # 强制安装JDK17+
  if [[ ${install_jdk} != 'true' ]]; then
    exit_check 1 "[info]JDK17+ is not installed, please install JDK environment."
  fi
  write_log "[INFO] Install JDK17"
  #安装jdk至${JDK_INSTALL_PATH}目录下
  real_obs_domain_name="none"
  real_obs_domain_name=${obs_domain_name}
  bash ${CURRENT_ENV_INIT_HOME}/install_jdk17.sh -v 17 -o ${real_obs_domain_name}/runner-install-script -p ${JDK_INSTALL_PATH} -c ${CURRENT_ENV_INIT_HOME}
  source /etc/profile
  JAVA_PATH=$(which ${JAVACMD})
  if [[ $? -ne 0 || -z ${JAVA_PATH} ]]; then
    exit_check 1 "[INFO] Jdk installation failed, please check your network."
  fi
  
  # 重新检查安装后的Java版本
  java_version=$(java -version 2>&1 | head -1 | cut -d'"' -f2)
  write_log "[INFO] Installed Java version: ${java_version}"
  
  # 验证是否为JDK17
  if [[ ! $java_version == 17* ]]; then
    exit_check 1 "[INFO] Failed to install JDK17. Current version: ${java_version}"
  fi
  
  if [[ $java_version == 1.* ]]; then
    # Java 8 及更早版本（1.x 格式）
    is_jre_8=true
  else
    # Java 9+ 版本（直接数字格式）
    is_jre_8=false
  fi
}

# 检查Runner进程
function check_process() {
  process=$(ps -ef | grep "octopus-runner-listener.jar" | grep "\--name ${runner_name}" | grep -v grep)
  if [[ $? -eq 0 ]]; then
    pid=$(echo ${process} | awk -F" " '{print $2}')
    exit_check 1 "Runner process [${pid}] with the same runner name [${runner_name}] is running, please stop it firstly."
  fi

  process=$(ps -ef | grep "octopus-runner-listener.jar" | grep "\--work-dir ${work_dir}" | grep -v grep)
  if [[ $? -eq 0 ]]; then
    pid=$(echo ${process} | awk -F" " '{print $2}')
    exit_check 1 "Runner process [${pid}] with the same working directory [${work_dir}], please stop or change it."
  fi
}

# 安装Node
function install_node() {
  mkdir -p "${work_dir}/runner/externals"
  cd "${work_dir}/runner/externals"
  install_node16
  install_node18
  install_node24
}

function install_node16() {
  if [ "$OS_ARCH" = "Darwin" ]; then
    download ${OCTOPUS_NODE_PREFIX_URL}/node16/node-v16.20.2-darwin-arm64.tar.gz node-v16.20.2-darwin-arm64.tar.gz
    tar -xzf node-v16.20.2-darwin-arm64.tar.gz
    rm -rf node16
    mv -f node-v16.20.2-darwin-arm64 node16
  elif [ "$OS_ARCH" = "arm" ]; then
    download ${OCTOPUS_NODE_PREFIX_URL}/node16/node-v16.20.2-linux-arm64.tar.gz node-v16.20.2-linux-arm64.tar.gz
    tar -xzf node-v16.20.2-linux-arm64.tar.gz
    rm -rf node16
    mv -f node-v16.20.2-linux-arm64 node16
  else
    download ${OCTOPUS_NODE_PREFIX_URL}/node16/node16.zip node16.zip
    unzip -o -q node16.zip
  fi
  chmod +x ./node16/bin/node
  ./node16/bin/node -v
}

function install_node18() {
  if [ "$OS_ARCH" = "Darwin" ]; then
    download ${OCTOPUS_NODE_PREFIX_URL}/node18/node-v18.20.2-darwin-arm64.tar.gz node-v18.20.2-darwin-arm64.tar.gz
    tar -xzf node-v18.20.2-darwin-arm64.tar.gz
    rm -rf node18
    mv -f node-v18.20.2-darwin-arm64 node18
  elif [ "$OS_ARCH" = "arm" ]; then
    download ${OCTOPUS_NODE_PREFIX_URL}/node18/node-v18.20.2-linux-arm64.tar.gz node-v18.20.2-linux-arm64.tar.gz
    tar -xzf node-v18.20.2-linux-arm64.tar.gz
    rm -rf node18
    mv -f node-v18.20.2-linux-arm64 node18
  else
    download ${OCTOPUS_NODE_PREFIX_URL}/node18/node18.zip node18.zip
    unzip -o -q node18.zip
  fi
  chmod +x ./node18/bin/node
  ./node18/bin/node -v
}

function install_node24() {
  if [ "$OS_ARCH" = "Darwin" ]; then
    download ${OCTOPUS_NODE_PREFIX_URL}/node24/node-v24.21.0-darwin-arm64.tar.gz node-v24.21.0-darwin-arm64.tar.gz
    tar -xzf node-v24.21.0-darwin-arm64.tar.gz
    rm -rf node24
    mv -f node-v24.21.0-darwin-arm64 node24
  elif [ "$OS_ARCH" = "arm" ]; then
    download ${OCTOPUS_NODE_PREFIX_URL}/node24/node-v24.21.0-linux-arm64.tar.gz node-v24.21.0-linux-arm64.tar.gz
    tar -xzf node-v24.21.0-linux-arm64.tar.gz
    rm -rf node24
    mv -f node-v24.21.0-linux-arm64 node24
  else
    download ${OCTOPUS_NODE_PREFIX_URL}/node24/node24.zip node24.zip
    unzip -o -q node24.zip
  fi
  chmod +x ./node24/bin/node
  ./node24/bin/node -v
}

# 下载和解压
function download_and_unzip_package() {
  cd ${AGENT_BASEHOME}
  download ${OCTOPUS_AGENT_URL} octopus-runner-${VERSION}.zip
  download ${OCTOPUS_AGENT_URL}.sha256 octopus-runner-${VERSION}.zip.sha256
  download ${OCTOPUS_CERT_URL} trusted.crt
  if command -v sha256sum > /dev/null 2>&1; then
        # 检查完整性
        sha256_1=$(cat octopus-runner-${VERSION}.zip.sha256 | awk '{print $1}')
        sha256_2=$(sha256sum octopus-runner-${VERSION}.zip | awk '{print $1}')
        if [[ "${sha256_1}" != "${sha256_2}" ]]; then
          exit_check 1 "Check octopus-runner-${VERSION}.zip sha256sum failed."
        fi
        write_log "[INFO] Check octopus-runner-${VERSION}.zip sha256sum successfully."
  fi
  unzip -o -q octopus-runner-${VERSION}.zip
  exit_check $? "Package octopus-runner-${VERSION}.zip failed."
  # 将解压后的Jar包放置到工作目录下
  cp ./octopus-runner-${VERSION}/octopus-runner-listener.jar ${work_dir}/runner/
  mkdir -p ${work_dir}/runner/certificates/
  cp trusted.crt ${work_dir}/runner/certificates/trusted.crt
  write_log "[INFO] Decompress octopus-runner-${VERSION}.zip successfully."
}

# 检查逻辑
function check_param_env() {
  # 执行用户校验
  check_user_permission
  # 检查Runner Group规范性
  check_runner_group_id
  # 检查Runner名称规范性
  check_runner_name
  # 检查Runner工作目录规范性
  check_workdir
  # 检查接入Token规范性
  check_access_token
  # 检查内存设置规范性
  check_mem_config
  # 检查安装unzip
  check_unzip
  # 下载基础环境安装包
  download_env_init_package
  # 检查Jdk
  check_jre
  # 检查Git
  check_git
  # 检查Docker
  check_docker
  # 检查Runner进程重复性
  check_process
}

# 下载基础环境安装包(jdk、git、docker安装脚本)
function download_env_init_package() {
  if [[ ${install_jdk} == 'true' || ${install_docker} == 'true' || ${install_git} == 'true' ]]; then
    cd ${AGENT_BASEHOME}
    download ${OCTOPUS_ENV_URL} octopus-env-init-new-${VERSION}.zip
    download ${OCTOPUS_ENV_URL}.sha256 octopus-env-init-new-${VERSION}.zip.sha256
    write_log "[INFO] Download installation package: ${OCTOPUS_ENV_URL}!"
    # check sha256
    sha256_1=$(cat octopus-env-init-new-${VERSION}.zip.sha256 | awk '{print $1}')
    sha256_2=$(sha256sum octopus-env-init-new-${VERSION}.zip | awk '{print $1}')
    if [[ "${sha256_1}" != "${sha256_2}" ]]; then
      exit_check 1 "Check octopus-env-init-new-${VERSION}.zip sha256sum failed."
    fi
    write_log "[INFO] Check octopus-env-init-new-${VERSION}.zip sha256sum successfully."
    unzip -o -q octopus-env-init-new-${VERSION}.zip
    exit_check $? "Unzip octopus-env-init-new-${VERSION}.zip failed."
    write_log "[INFO] Decompress octopus-env-init-new-${VERSION}.zip package successfully."
  fi
}

function check_docker() {
  DOCKER_PATH=$(which docker)
  if [[ $? -ne 0 || -z ${DOCKER_PATH} ]]; then
    if [[ ${install_docker} == 'true' ]]; then
      write_log "[INFO] No docker found, now install docker..."
      real_obs_domain_name="none"
      swr_host="none"
      if [[ ${hcs} == 'true' ]]; then
        real_obs_domain_name=${obs_domain_name}
        if [[ -z "${swr_domain_name}" ]]; then
          swr_host=swr.${region_id}.${external_global_domain_name}
        else
          swr_host=${swr_domain_name}
        fi
      fi
      real_obs_domain_name=${obs_domain_name}
      bash ${CURRENT_ENV_INIT_HOME}/install_docker.sh -v "docker-25.0.2" -o ${real_obs_domain_name}/runner-install-script -p ${CURRENT_ENV_INIT_HOME} -i ${swr_host}
      write_log "[INFO] Install docker completely."
      DOCKER_PATH=$(which docker)
      if [[ $? -ne 0 || -z ${DOCKER_PATH} ]]; then
        exit_check 1 "Docker installation failed, please check your network."
      fi
      if [[ ${cluster_resource_type} == 'dedicate-hosted' ]]; then
        chown -R root:docker /var/run/docker.sock
        mkdir -p /etc/docker
        docker_root_config={\"data-root\":\"/opt/cloud/docker\"}
        echo ${docker_root_config} > /etc/docker/daemon.json
        systemctl daemon-reload
        systemctl restart docker
      fi
    else
      exit_check 1 "Docker is not installed, please install docker."
    fi
  else
    if [[ ${hcs} == 'true' && ! -f "/etc/docker/daemon.json" ]]; then
      if [[ -z "${swr_domain_name}" ]]; then
        swr_host=swr.${region_id}.${external_global_domain_name}
      else
        swr_host=${swr_domain_name}
      fi
      echo_swr_domain={\"insecure-registries\":[\"$swr_host\"]}
      mkdir -p /etc/docker
      echo ${echo_swr_domain} >/etc/docker/daemon.json
      systemctl daemon-reload
      systemctl restart docker
    fi
    if [ $(ps -ef | grep docker | grep -v grep | wc -l) -gt 1 ]; then
      write_log "[INFO] Docker already started, version: docker-25.0.2"
    else
      systemctl restart docker
    fi
  fi
}

# 检查Git安装
function check_git() {
  GIT_PATH=$(which git)
  if [[ $? -ne 0 || -z ${GIT_PATH} ]]; then
    if [[ ${install_git} == 'true' ]]; then
      write_log "[INFO] Install git start..."
      if [[ ${hcs} == 'true' || ${cluster_resource_type} == 'dedicate-hosted' ]]; then
        install_git_hcs
      else
        if [[ -z ${OS_OPENSUSE} ]]; then
            yum -y install git
        else
            zypper install -y git
        fi
        if [[ $? -ne 0 ]]; then
          apt-get install git
          if [[ $? -ne 0 ]]; then
            install_git_hcs
#            exit_check 1 "Command [ yum -y install git ] failed, please check your network and yum repository."
          fi
        fi
        GIT_PATH=$(which git)
        if [[ $? -ne 0 || -z ${GIT_PATH} ]]; then
          exit_check 1 "Command [ yum -y install git ] failed, please check your network and yum repository."
        fi
      fi
    else
      exit_check 1 "Git is not installed, please install git."
    fi
  fi
}

function install_git_hcs() {
  case $(arch) in
  x86_64)
    package_url=https://${obs_domain_name}/runner-install-script/latest/git-2.27.0-2.h9.eulerosv2r10.x86_64.rpm
    download ${package_url} git-2.27.0-2.h9.eulerosv2r10.x86_64.rpm
    rpm -ivh git-2.27.0-2.h9.eulerosv2r10.x86_64.rpm --nodeps
    ;;
  aarch64)
    package_url=https://${obs_domain_name}/runner-install-script/latest/git-2.27.0-2.h15.r1.eulerosv2r10.aarch64.rpm
    download ${package_url} git-2.27.0-2.h15.r1.eulerosv2r10.aarch64.rpm
    rpm -ivh git-2.27.0-2.h15.r1.eulerosv2r10.aarch64.rpm --nodeps
    ;;
  *)
    exit_check 1 "Git install failed."
    ;;
  esac
  GIT_PATH=$(which git)
  if [[ $? -ne 0 || -z ${GIT_PATH} ]]; then
    exit_check 1 "Git install failed."
  fi
  if [[ ${cluster_resource_type} == 'dedicate-hosted' ]]; then
    init_git_lfs
  fi
}

function init_git_lfs() {
  write_log "[INFO] Install git-lfs start..."
  case $(arch) in
  x86_64)
    package_url=https://${obs_domain_name}/runner-install-script/latest/git-lfs-linux-amd64-v3.2.0.p1.tar.gz
    download ${package_url} git-lfs-linux-amd64-v3.2.0.p1.tar.gz
    tar -xzf git-lfs-linux-amd64-v3.2.0.p1.tar.gz -C "/usr/bin/"
    ;;
  aarch64)
    package_url=https://${obs_domain_name}/runner-install-script/latest/git-lfs-linux-arm64-v3.2.0.p1.tar.gz
    download ${package_url} git-lfs-linux-arm64-v3.2.0.p1.tar.gz
    tar -xzf git-lfs-linux-arm64-v3.2.0.p1.tar.gz -C "/usr/bin/"
    ;;
  *)
    exit_check 1 "Git-lfs install failed."
    ;;
  esac
  chmod 755 /usr/bin/git-lfs && git lfs install
  write_log "[INFO] Install git-lfs successfully."
  GIT_PATH=$(which git-lfs)
  if [[ $? -ne 0 || -z ${GIT_PATH} ]]; then
    exit_check 1 "Git-lfs install failed."
  fi
  rm -rf git-lfs-linux-*.tar.gz
}

# 初始化全局变量
function init_runner_url() {
  DOMAIN_NAME=${obs_domain_name}
  if [[ ${hcs} == 'true' ]]; then
    OCTOPUS_AGENT_URL=https://${DOMAIN_NAME}/runner-install-script/${VERSION}/octopus-runner-${VERSION}_zip
    OCTOPUS_ENV_URL=https://${DOMAIN_NAME}/runner-install-script/${VERSION}/octopus-env-init-new-${VERSION}_zip
    OCTOPUS_NODE_PREFIX_URL=https://${DOMAIN_NAME}/runner-install-script/node
    OCTOPUS_CERT_URL=https://${DOMAIN_NAME}/runner-install-script/${VERSION}/certificates/trusted.crt
  else
    OCTOPUS_AGENT_URL=https://${DOMAIN_NAME}/runner-install-script/${VERSION}/octopus-runner-${VERSION}.zip
    OCTOPUS_ENV_URL=https://${DOMAIN_NAME}/runner-install-script/${VERSION}/octopus-env-init-new-${VERSION}.zip
    OCTOPUS_NODE_PREFIX_URL=https://${DOMAIN_NAME}/runner-install-script/node
    OCTOPUS_CERT_URL=https://${DOMAIN_NAME}/runner-install-script/${VERSION}/certificates/trusted.crt
  fi
  # 打印Runner版本
  write_log "[INFO] Runner version: ${VERSION}"
}

# 创建目录
function create_dir() {
  if [[ ! -d ${AGENT_BASEHOME} ]]; then
    mkdir -p ${AGENT_BASEHOME}
  fi
  if [[ ! -d ${JDK_INSTALL_PATH} ]]; then
    mkdir -p ${JDK_INSTALL_PATH}
  fi
  # 脚本运行日志记录
  install_log_path=${AGENT_BASEHOME}/logs
  if [[ ! -d ${install_log_path} ]]; then
    mkdir -p ${AGENT_BASEHOME}/logs
    touch ${OCTOPUS_AGENT_LOG}
  fi
  # Runner进程号
  if [[ ! -d ${AGENT_BASEHOME}/process ]]; then
    mkdir -p ${AGENT_BASEHOME}/process
  fi
}

function install_octopus_runner() {
  # 主程序启动参数
  MAIN_CLASS_ARGS="--name ${runner_name}"
  if [ -n "$apig_domain" ]; then
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --access-token ${access_token}"
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --apig-url ${apig_domain}"
  else
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --url ${grpc_url}"
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --labels ${cluster_resource_type},${runner_group_name}"
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --only-match-labels --ssl"
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --access-token ${runner_access_token}"
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --resource-type VM"
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --push-mode"
  fi
  if [ -n "$extra_labels" ]; then
    MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --extra-labels ${extra_labels}"
  fi
  MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --group-id ${runner_group_id}"
  MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --work-dir ${work_dir}"
  extra_config=$(echo -n "{\"auto_install_docker\":${install_docker},\"auto_install_git\":${install_git},\"auto_install_jdk\":${install_jdk},\"register_service\":${register_service}}" | base64 -w 0)
  MAIN_CLASS_ARGS="${MAIN_CLASS_ARGS} --extra-config ${extra_config}"

  cd "${AGENT_BASEHOME}/octopus-runner-${VERSION}"
  process_count=$(ps -ef | grep "octopus-runner-listener.jar" | grep -v grep | wc -l)
  if [[ $process_count -eq 0 ]]; then
    true >"${AGENT_BASEHOME}/process/${runner_name}.pid"
  fi
  # JVM参数
  JVM_ARGS="-XX:MaxMetaspaceSize=256m -XX:MetaspaceSize=256m -XX:MaxDirectMemorySize=1000m $JVM_ARGS"
  JVM_ARGS="-Dlog.home=${work_dir}/runner/log $JVM_ARGS"
  if [[ ${is_jre_8} != 'true' ]]; then
    JVM_ARGS="--add-opens java.base/java.util=ALL-UNNAMED --add-opens java.base/java.lang=ALL-UNNAMED --add-opens java.base/java.lang.reflect=ALL-UNNAMED --add-opens java.base/java.io=ALL-UNNAMED --add-opens java.base/java.math=ALL-UNNAMED --add-opens java.base/java.net=ALL-UNNAMED --add-opens java.base/java.nio=ALL-UNNAMED --add-opens java.base/java.security=ALL-UNNAMED --add-opens java.base/java.text=ALL-UNNAMED --add-opens java.base/java.time=ALL-UNNAMED --add-opens java.base/java.util=ALL-UNNAMED --add-opens java.base/jdk.internal.access=ALL-UNNAMED --add-opens java.base/jdk.internal.misc=ALL-UNNAMED --add-opens java.desktop/java.awt.font=ALL-UNNAMED --add-opens java.base/sun.nio.ch=ALL-UNNAMED --add-opens java.base/sun.security.x509=ALL-UNNAMED --add-opens java.base/sun.security.util=ALL-UNNAMED --add-opens java.base/javax.crypto=ALL-UNNAMED --add-opens java.base/sun.security.pkcs=ALL-UNNAMED $JVM_ARGS"
  fi

  which /bin/tee >/dev/null 2>&1
  source /etc/profile

  # 启动Runner
  JAVACMD=`which java`
  cd ${work_dir}/runner
  if [[ ${register_service} == 'true' ]]; then
    register_user_runner_service "cd ${work_dir}/runner && nohup ${JAVACMD} ${JAVA_START_HEAP} ${JAVA_MAX_HEAP} $JVM_ARGS -jar ${work_dir}/runner/octopus-runner-listener.jar ${MAIN_CLASS_ARGS} > /dev/null 2>> ${OCTOPUS_AGENT_RUNNING_LOG} &"
  else
    exec nohup ${JAVACMD} ${JAVA_START_HEAP} ${JAVA_MAX_HEAP} $JVM_ARGS -jar ${work_dir}/runner/octopus-runner-listener.jar ${MAIN_CLASS_ARGS} > /dev/null 2>> ${OCTOPUS_AGENT_RUNNING_LOG} &
  fi
}

# 自定义执行机注册为服务，HCS中限制只能使用root
function register_user_runner_service() {
  USER=$(whoami)
  # 增加启动脚本
  SERVICE_START_FILE_PATH="${work_dir}/${runner_name}"
  SERVICE_START_POST_FILE_PATH="${work_dir}/start_post_${runner_name}.sh"
  echo "#!/bin/bash" >${SERVICE_START_FILE_PATH}
  echo "source /etc/profile" >>${SERVICE_START_FILE_PATH}
  echo $1 >>${SERVICE_START_FILE_PATH}
  set_oom_adj
  chmod 500 ${SERVICE_START_FILE_PATH} ${SERVICE_START_POST_FILE_PATH}
  echo "[Unit]" >${runner_name}.service
  echo "Description=${runner_name}" >>${runner_name}.service
  echo "After=network.target" >>${runner_name}.service
  echo "[Service]" >>${runner_name}.service
  echo "User=${USER}" >>${runner_name}.service
  echo "Type=forking" >>${runner_name}.service
  echo "Restart=on-failure" >>${runner_name}.service
  echo "RestartSec=60s" >>${runner_name}.service
  echo "StartLimitInterval=0" >>${runner_name}.service
  echo "ExecStart=/bin/bash ${SERVICE_START_FILE_PATH}" >>${runner_name}.service
  echo "ExecStartPost=/bin/bash ${SERVICE_START_POST_FILE_PATH}" >>${runner_name}.service
  echo "PrivateTmp=false" >>${runner_name}.service
  echo "LimitNOFILE=6553500" >>${runner_name}.service
  echo "LimitCORE=6553500" >>${runner_name}.service
  echo "TasksMax=6553500" >>${runner_name}.service
  echo "[Install]" >>${runner_name}.service
  echo "WantedBy=multi-user.target" >>${runner_name}.service
  if [ -d "/usr/lib/systemd/system/" ]; then
    mv ${runner_name}.service /usr/lib/systemd/system/
  elif [ -d "/lib/systemd/system/" ]; then
    echo "Maybe ubuntu system."
    mv ${runner_name}.service /lib/systemd/system/
  fi
  uninstall_runner_service_scripts
  systemctl daemon-reload
  systemctl enable ${runner_name}.service
  systemctl restart ${runner_name}.service
}

function uninstall_runner_service_scripts() {
UNINSTALL_FILE_PATH="${work_dir}/uninstall_${runner_name}.sh"
echo "#!/bin/bash" >${UNINSTALL_FILE_PATH}
echo "source /etc/profile" >>${UNINSTALL_FILE_PATH}
cat << EOF > ${UNINSTALL_FILE_PATH}
#!/bin/bash
if [[ -e "/usr/lib/systemd/system/${runner_name}.service" ]] || [[ -e "/lib/systemd/system/${runner_name}.service" ]]; then
  systemctl stop ${runner_name}.service
  systemctl disable ${runner_name}.service
  rm -f /usr/lib/systemd/system/${runner_name}.service
  rm -f /lib/systemd/system/${runner_name}.service
  systemctl daemon-reload
fi
EOF
chmod 500 ${UNINSTALL_FILE_PATH}
}

# 防止内存过高不要优先关闭Runner进程
function set_oom_adj() {
echo "#!/bin/bash" >${SERVICE_START_POST_FILE_PATH}
SERVICE_START_POST_FILE_PATH="${work_dir}/start_post_${runner_name}.sh"
cat << EOF >> ${SERVICE_START_POST_FILE_PATH}
work_dir=${work_dir}
runner_name=${runner_name}
EOF

cat << 'EOF' >> ${SERVICE_START_POST_FILE_PATH}
sleep 5
process=$(ps -ef | grep "octopus-runner-listener.jar" | grep "\--name ${runner_name}" | grep "\--work-dir ${work_dir}" | grep -v grep)
if [[ $? -eq 0 ]]; then
  pid=$(echo ${process} | awk -F" " '{print $2}')
  file_oom_adj=/proc/${pid}/oom_adj
  if [[ -f "$file_oom_adj" ]]; then
      echo -16 > ${file_oom_adj}
  fi
  file_oom_adj_new=/proc/${pid}/oom_score_adj
  if [[ -f "$file_oom_adj_new" ]]; then
      echo -16 > ${file_oom_adj_new}
  fi
fi
EOF
}

# 检查Runner安装结果
function check_install_result() {
  write_log "[INFO] Wait runner starting..."
  if [[ $? -eq 0 ]]; then
    sleep 20
    process=$(ps -ef | grep "octopus-runner-listener.jar" | grep "\--name ${runner_name}" | grep -v grep)
    if [[ $? -ne 0 ]]; then
      write_log "[ERROR] Start runner failed, not found runner process, please check ${OCTOPUS_AGENT_RUNNING_LOG}, error message as follows.\n"
      if [[ -e "${OCTOPUS_AGENT_RUNNING_LOG}" ]]; then
        tail -40 ${OCTOPUS_AGENT_RUNNING_LOG}
      fi
      rollback_service
      exit 1
    fi
    pid=$(echo ${process} | awk -F" " '{print $2}')
    echo "${pid}" >>"${AGENT_BASEHOME}/process/${runner_name}.pid"
    file_oom_adj=/proc/${pid}/oom_adj
    if [[ -f "$file_oom_adj" ]]; then
        echo -16 > ${file_oom_adj}
    fi
    file_oom_adj_new=/proc/${pid}/oom_score_adj
    if [[ -f "$file_oom_adj_new" ]]; then
        echo -16 > ${file_oom_adj_new}
    fi
    write_log "[INFO] Start runner successfully: [${pid}]"
  else
    write_log "[ERROR] Start runner failed."
    rollback_service
  fi
}

function rollback_service() {
  if [[ -e "/usr/lib/systemd/system/${runner_name}.service" ]] || [[ -e "/lib/systemd/system/${runner_name}.service" ]]; then
    systemctl stop ${runner_name}.service
    systemctl disable ${runner_name}.service
    rm -f /usr/lib/systemd/system/${runner_name}.service
    rm -f /lib/systemd/system/${runner_name}.service
    systemctl daemon-reload
  fi
}

# 清理自运维路径下的文件
function clear_package_and_files() {
  rm -rf ${AGENT_BASEHOME}/octopus-runner-${VERSION}.*
  rm -rf ${AGENT_BASEHOME}/octopus-env*
}

# 主函数
function main() {
  # 创建自运维路径
  create_dir
  write_log "[INFO] 1.Prepare to install runner successfully."
  # 生成启动包下载URL
  init_runner_url
  # 参数和环境校验
  check_param_env
  write_log "[INFO] 2.Check parameters and environment successfully."
  # 清理机器上历史存量自运维目录
  clear_package_and_files
  write_log "[INFO] 3.Clear historic directory successfully."
  # 下载和解压Runner安装包
  download_and_unzip_package
  write_log "[INFO] 4.Download and decompress runner packages successfully."
  # 下载和解压node安装包
  install_node
  write_log "[INFO] 4.Install node end."
  # 安装Runner
  install_octopus_runner
  # 检查Runner安装结果
  check_install_result
  write_log "[INFO] 5.Install runner successfully."
  # 清理机器上自运维目录
  clear_package_and_files
  write_log "[INFO] Runner execution logs printed: ${OCTOPUS_AGENT_RUNNING_LOG}"
  write_log "[INFO] Runner installation logs printed: ${OCTOPUS_AGENT_LOG}"
}

# Runner版本维护
VERSION=latest
if [[ -z ${agent_version} ]]; then
  write_log "[INFO] Runner version: latest"
else
  VERSION=${agent_version}
  write_log "[INFO] Runner version: ${agent_version}"
fi

# 参数初始化
JAVA_START_HEAP="Xms256m"
JAVA_MAX_HEAP="Xmx512m"
JAVACMD="java"

OS=$(uname -s)
ARCH=$(uname -m)
if [ "$OS" = "Darwin" ]; then
    echo "操作系统: macOS"
    OS_ARCH="Darwin"
else
    echo "操作系统: $OS"
    case $ARCH in
        "arm64"|"aarch64")
            echo "架构: ARM"
            OS_ARCH="arm"
            ;;
        *)
            echo "架构: $ARCH"
            OS_ARCH="x86"
            ;;
    esac
fi
# 基础环境安装相关参数
OCTOPUS_ENV_URL=https://${obs_domain_name}/${VERSION}/octopus-runner-env-install-${VERSION}.zip
OCTOPUS_AGENT_URL=https://${obs_domain_name}/${VERSION}/octopus-runner-${VERSION}.zip
JDK_INSTALL_PATH=/usr/local
CURRENT_ENV_INIT_HOME=/opt/octopus-runner/octopus-env-init-new-${VERSION}

# 自运维安装目录
AGENT_BASEHOME=/opt/octopus-runner

# 运行脚本输出日志路径
OCTOPUS_AGENT_LOG=/opt/octopus-runner/logs/octopus-runner.log
OCTOPUS_AGENT_RUNNING_LOG=${work_dir}/runner/log/SchedulerRunnerListener.log
mkdir -p ${work_dir}/runner/log

# 当前系统是否为openSUSE
OS_OPENSUSE=$(cat /etc/os-release | grep "NAME=\"openSUSE")

# 启动主函数
main
