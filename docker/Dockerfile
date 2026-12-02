# Octopus Runner 容器镜像(linux/riscv64)
# 基于 openEuler 24.03 LTS SP4 riscv64 rva23 基础镜像
# 构建期只安装运行环境(git / JDK17 / nodejs)并部署 runner 本体,
# 不注册、不启动 —— 注册与启动由 entrypoint.sh 在容器运行期完成,
# 以此替代原安装脚本的 systemd 服务形态。
FROM hub-harbor.oepkgs.net/oerv-ci/openeuler-24.03-lts-sp4-riscv64-rva23:latest

ARG OBS_DOMAIN=cn-north-4-octopus-gitcode-runner.obs.cn-north-4.myhuaweicloud.com
ARG RUNNER_VERSION=latest
ARG RUNNER_HOME=/opt/runner

ENV RUNNER_HOME=/opt/runner

# ------------------------------------------------------------------
# 0. 替换软件源为 ISCAS 镜像站
#    - repo.openeuler.org → fast-mirror.isrc.ac.cn/openeuler
#      (镜像站目录结构与官方源一致,如 /openeuler/openEuler-24.03-LTS-SP4/)
#    - 关闭 metalink,启用 baseurl,确保走指定的镜像站
# ------------------------------------------------------------------
RUN sed -i \
      -e 's|repo.openeuler.org|fast-mirror.isrc.ac.cn/openeuler|g' \
      -e 's|^metalink|#metalink|' \
      -e 's|^#baseurl|baseurl|' \
      /etc/yum.repos.d/*.repo

# ------------------------------------------------------------------
# 1. 基础依赖
#    - git / java-17-openjdk-headless : 原脚本 -c/-j false 的前置要求
#    - unzip                          : 原脚本解压 runner 包的必需工具
#    - nodejs                         : riscv64 原生运行时,替代原脚本
#                                       下载的 x86_64 node 包(不兼容)
#    - curl                           : 构建期下载安装包用
# ------------------------------------------------------------------
RUN dnf makecache \
 && dnf -y install \
      git \
      java-17-openjdk-headless \
      unzip \
      nodejs \
      curl \
 && dnf clean all \
 && rm -rf /var/cache/dnf

# ------------------------------------------------------------------
# 2. 部署 runner 本体(复刻原脚本 download_and_unzip_package 逻辑)
#    - 下载 octopus-runner-<version>.zip 并做 sha256 校验
#    - jar 放到 ${RUNNER_HOME}/runner/
#    - 下载平台 CA 证书 trusted.crt 放到 ${RUNNER_HOME}/runner/certificates/
# ------------------------------------------------------------------
RUN mkdir -p /opt/octopus-runner ${RUNNER_HOME}/runner/certificates \
 && cd /opt/octopus-runner \
 && curl -fsSL -o octopus-runner.zip \
      "https://${OBS_DOMAIN}/runner-install-script/${RUNNER_VERSION}/octopus-runner-${RUNNER_VERSION}.zip" \
 && curl -fsSL -o octopus-runner.zip.sha256 \
      "https://${OBS_DOMAIN}/runner-install-script/${RUNNER_VERSION}/octopus-runner-${RUNNER_VERSION}.zip.sha256" \
 && echo "$(awk '{print $1}' octopus-runner.zip.sha256)  octopus-runner.zip" | sha256sum -c - \
 && unzip -o -q octopus-runner.zip \
 && cp octopus-runner-${RUNNER_VERSION}/octopus-runner-listener.jar ${RUNNER_HOME}/runner/ \
 && curl -fsSL -o ${RUNNER_HOME}/runner/certificates/trusted.crt \
      "https://${OBS_DOMAIN}/runner-install-script/${RUNNER_VERSION}/certificates/trusted.crt" \
 && rm -rf /opt/octopus-runner

# ------------------------------------------------------------------
# 3. 运行用户与权限
#    容器以 root 启动,entrypoint 创建 WORK_DIR 并软链 jar/证书后
#    通过 runuser 降权为 runner 用户执行 java(需要能写 /opt 下 token
#    签发的任意工作目录)。
# ------------------------------------------------------------------
RUN useradd -u 1000 -m -d /home/runner -s /bin/bash runner \
 && mkdir -p ${RUNNER_HOME}/runner/log \
 && chown -R runner:runner ${RUNNER_HOME} /home/runner

WORKDIR ${RUNNER_HOME}

COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /entrypoint.sh

# 注意:不加 USER runner —— 需 root 创建 WORK_DIR 后由 entrypoint 降权
ENTRYPOINT ["/entrypoint.sh"]
