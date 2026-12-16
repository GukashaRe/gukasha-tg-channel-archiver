# nginx-pqc-builder

用 **OpenSSL 最新版** 编译 **带后量子密码（PQC）能力** 的 nginx，产出可直接安装的 `.deb` / `.rpm` 和免安装的 tar 包。

![GitHub Actions](https://img.shields.io/github/actions/workflow/status/GukashaRe/nginx-pqc-builder/nginx_build.yml?branch=main)
![License](https://img.shields.io/badge/license-MIT-blue)

---

## 这个项目构建什么

| 组件 | 说明 |
| --- | --- |
| **Nginx** | 最新稳定版（默认）或主线版，支持 HTTP/2、HTTP/3、stream、mail 等完整模块 |
| **OpenSSL** | 从上游最新 release 源码编译，启用 TLS 1.3，包含 ML-KEM / ML-DSA 后量子算法 |
| **链接方式** | `no-shared` 静态链接 —— 产出的 nginx 二进制自带 OpenSSL 代码，**运行时不依赖系统 libssl** |

构建产物：

- `nginx-pqc-linux-amd64.tar.gz` —— 免安装，解压即用
- `nginx-pqc_<nginx版本>~<openssl版本>_amd64.deb` —— Debian / Ubuntu
- `nginx-pqc-<nginx版本>~<openssl版本>-1.x86_64.rpm` —— RHEL / CentOS / Fedora
- `SHA256SUMS` —— 全部产物的校验和

---

## 使用方法

### 方式一：一键脚本（推荐）

一条命令自动下载并安装/更新到最新版本：

```bash
curl -fsSL https://github.com/GukashaRe/nginx-pqc-builder/raw/refs/heads/main/install.sh | sudo bash
```

指定 nginx 分支（稳定版 / 主线版）：

```bash
# 主线版（奇数次版本，如 1.31.x）
curl -fsSL .../install.sh | sudo bash -s -- --branch mainline

# 指定 nginx / OpenSSL 版本
curl -fsSL .../install.sh | sudo bash -s -- --nginx 1.30.9 --openssl 4.1.1
```

脚本会自动：检测本机是否已安装 → 已安装则更新到最新 Release，未安装则提示并退出（首次安装请加 `--install`）→ 判断系统包管理器（deb/rpm/tar）→ 查询版本 → 下载 Release 资产 → 校验 SHA256 → 安装或更新。

其他参数：

```bash
--update                显式更新（默认：检测到已安装则更新；未安装会提示并退出）
--install               强制安装/重装（跳过“已安装才更新”检测）
--uninstall             卸载
--method deb|rpm|tar    指定安装方式（默认自动）
--prefix <路径>         tar 方式的安装路径（默认 /usr/local/nginx）
--proxy <url>           通过本地代理下载（如 http://127.0.0.1:10808）
--help                  查看帮助
```

使用本地代理（与 curl 的环境变量保持一致）：

```bash
# 方式 A：环境变量（注意 sudo 会清除环境变量，需要 -E）
export HTTPS_PROXY=http://127.0.0.1:10808
curl -fsSL .../install.sh | sudo -E bash -s -- --branch mainline

# 方式 B：直接传参数
curl -fsSL .../install.sh | sudo bash -s -- --branch mainline --proxy http://127.0.0.1:10808
```

脚本会自动读取 `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY`（大小写均可），并传给所有 curl 请求。

### 方式二：deb 手动安装

```bash
sudo dpkg -i nginx-pqc_*.deb
sudo systemctl enable --now nginx-pqc
```

装完后命令行直接可用：

```bash
nginx -v            # nginx version: nginx/1.31.11
nginx -V            # 查看编译参数，确认 built with OpenSSL 4.1.1
nginx -t            # 配置语法检查
nginx -s reload     # 热重载
```

也可以直接用别名 `nginx-pqc`（和系统里其它 nginx 区分）。

### 方式三：tar 包

```bash
tar -xzf nginx-pqc-linux-amd64.tar.gz
cd nginx-pqc
sudo ./start-nginx.sh
```

### 方式四：rpm

```bash
sudo rpm -ivh nginx-pqc-*.rpm
```

### 校验完整性

```bash
sha256sum -c SHA256SUMS
```

---

## 启用后量子密码（PQC）

OpenSSL 4.x 默认包含 ML-KEM / ML-DSA 后量子算法，nginx 里只需要启用 TLS 1.3：

```nginx
server {
    listen 443 ssl;
    http2 on;
    ssl_certificate     /usr/local/nginx/conf/cert.pem;
    ssl_certificate_key /usr/local/nginx/conf/key.pem;
    ssl_protocols       TLSv1.3;
}
```

验证协商结果：

```bash
# 本机测试
openssl s_client -tls1_3 -groups X25519MLKEM768 -connect 127.0.0.1:443

# 查看支持的 KEM 算法
openssl list -kem-algorithms
```

`X25519MLKEM768` 是 OpenSSL 4.x 提供的混合密钥交换（X25519 + ML-KEM-768），客户端连接时会优先协商。

---

## 自动构建

### 定时构建

每月 1 日和 16 日 00:00 UTC 自动检查上游 nginx / OpenSSL 是否有新版本，**有新版本才构建**，避免每半月空跑。

### 手动触发

GitHub Actions 页面 → `Build Nginx with Post-Quantum OpenSSL` → `Run workflow`，可选参数：

| 参数 | 说明 |
| --- | --- |
| `nginx_branch` | `stable`（稳定版，偶数次版本如 1.30.x）或 `mainline`（主线版，奇数次版本如 1.31.x） |
| `nginx_version` | 指定具体 nginx 版本（如 `1.30.9`），留空按分支自动取最新 |
| `openssl_version` | 指定 OpenSSL 版本或 tag，留空自动取最新 release |
| `force_rebuild` | 即使该版本 Release 已存在也强制重新构建 |

### 构建流程

1. **preflight**：轻量解析版本号，检查目标 tag 是否已有 Release，已存在则跳过整个构建
2. 编译 OpenSSL（静态库，产物缓存）
3. 给旧版 nginx 打 OpenSSL 4.0 兼容补丁（nginx ≥ 1.29.4 自动跳过）
4. 编译 nginx（检测到 QUIC API 时尝试启用 HTTP/3，失败自动回退 HTTP/2）
5. 验证：`nginx -V`、静态链接检查、HTTP/HTTPS/TLS 1.3 握手、PQC 密钥交换测试
6. 打包 tar / deb / rpm，生成校验和
7. 安装包冒烟测试（真实安装 + 启动 + 访问）
8. 自动抓取本次 nginx / OpenSSL 更新内容，写入 Release 正文发布

---

## 开发

### 本地编译

需要 Linux 环境（构建脚本依赖 apt、systemd 等）：

```bash
# 1. 编译 OpenSSL（静态）
export OPENSSL_PREFIX="$PWD/openssl-prefix"
git clone --depth 1 --branch openssl-4.1.1 https://github.com/openssl/openssl openssl-src
cd openssl-src
./config --prefix="$OPENSSL_PREFIX" --openssldir="$OPENSSL_PREFIX" \
  --libdir=lib enable-tls1_3 no-shared no-tests no-docs
make -j"$(nproc)" && make install_sw

# 2. 编译 nginx
cd ..
wget https://nginx.org/download/nginx-1.31.11.tar.gz
tar -xzf nginx-1.31.11.tar.gz
cd nginx-1.31.11
./configure --prefix=/usr/local/nginx --with-http_ssl_module --with-http_v2_module \
  --with-http_v3_module --with-http_stub_status_module --with-stream --with-mail \
  --with-cc-opt="-I$OPENSSL_PREFIX/include" --with-ld-opt="-L$OPENSSL_PREFIX/lib"
make -j"$(nproc)"
```

### 默认配置说明

- 默认 `nginx.conf` 注册为 **conffile**，升级时保留用户修改，不会被包内默认配置覆盖
- 已把默认配置里的 `#user nobody;` 改为 `user nginx;`，与 postinstall 创建的用户一致
- `/usr/local/nginx/conf/*.key` 权限收紧为 0600

---

## 目录结构

```
.github/workflows/nginx_build.yml   # 构建 + 测试 + 打包 + 发布
install.sh                           # 一键下载 & 安装 / 更新脚本
```

---

## 许可

MIT
