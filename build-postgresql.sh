#!/bin/bash
set -euo pipefail

POSTGRESQL_VERSION=17.7
INSTALL_DIR=/usr/local/pgsql
DATA_DIR=/opt/pgdata
DB_USER=postgres
numcpus=$(nproc --all)
basedir=$(dirname $(readlink -f $0))
deps="$basedir/deps"
dist="$basedir/dist"
log="$basedir/build_log"

function logger() {
  TIMESTAMP=$(date +'%Y-%m-%d %H:%M:%S')
  case "$1" in
    debug)
      echo -e "$TIMESTAMP \033[36mDEBUG\033[0m $2" 
      ;;
    info)
      echo -e "$TIMESTAMP \033[30;32mINFO\033[0m $2" 
      ;;
    warn)
      echo -e "$TIMESTAMP \033[33mWARN\033[0m $2" 
      ;;
    error)
      echo -e "$TIMESTAMP \033[30;31mERROR\033[0m $2"  && exit 1
      ;;
    *)
      ;;
  esac
}


get_latest_version() {
    local app_repo="$1"
    local given_ver="$2"

    if [[ -n "$given_ver" ]]; then
        printf '%s' "$given_ver"
        return 0
    fi

    curl -fsSL "https://api.github.com/repos/${app_repo}/releases/latest" |grep "tag_name"|sed -E 's/.*"([^"]+)".*/\1/'
}


build_download_plan() {
    # Resolve versions (if empty, fetch latest)
    POSTGRESQL_VERSION="${POSTGRESQL_VERSION:-}"
    TIMESCALEDB_VERSION="${TIMESCALEDB_VERSION:-}"
    OPENSSL_VERSION="${OPENSSL_VERSION:-}"
    LIBEDIT_VERSION="${LIBEDIT_VERSION:-}"
    NCURSES_VERSION="${NCURSES_VERSION:-}"

    TIMESCALEDB_VERSION="$(get_latest_version "timescale/timescaledb" "$TIMESCALEDB_VERSION")"
    OPENSSL_VERSION="$(get_latest_version "openssl/openssl" "$OPENSSL_VERSION")"

    # Postgres 官方 tarball 不在 GitHub release，这里仅在未给定时使用脚本默认值
    if [[ -z "$POSTGRESQL_VERSION" ]]; then
        POSTGRESQL_VERSION="17.7"
    fi

    # libedit/ncurses 的“最新版本”不走 GitHub release，未给定时使用脚本默认 tar 名
    LIBEDIT_VERSION="${LIBEDIT_VERSION:-20251016-3.1}"
    NCURSES_VERSION="${NCURSES_VERSION:-}"

    postgresql_tar="postgresql-${POSTGRESQL_VERSION}.tar.bz2"
    postgresql_url="https://ftp.postgresql.org/pub/source/v${POSTGRESQL_VERSION}/${postgresql_tar}"

    timescaledb_tar="${TIMESCALEDB_VERSION}.tar.gz"
    timescaledb_url="https://github.com/timescale/timescaledb/archive/refs/tags/${timescaledb_tar}"

    openssl_tar="${OPENSSL_VERSION}.tar.gz"
    openssl_url="https://github.com/openssl/openssl/releases/download/${OPENSSL_VERSION}/${openssl_tar}"

    libedit_tar="libedit-${LIBEDIT_VERSION}.tar.gz"
    libedit_url="https://thrysoee.dk/editline/${libedit_tar}"

    ncurses_tar="ncurses.tar.gz"
    ncurses_url="https://invisible-island.net/datafiles/release/${ncurses_tar}"
}


function checkCN() {
    Iscn=$(curl -sS ipinfo.io | grep "\"country\": \"CN\"")
    if [[ "$Iscn" != "" ]];then
       logger info "Location is CN"
       ProxyUrl=https://gh-proxy.com/
       REGISTRY_MIRROR=CN
    else
       ProxyUrl=""
    fi
}

download_package() {
    cd $basedir/soft
    if [ -f "$1" ]; then
        logger warn "Found $1 in the dir"
    else
        logger info "Downloading soft $1"
        if ! curl -L -O "$2" 2>/dev/null; then
            logger error "Unable to download $1!"
        fi
    fi
}


prepare_package() {
    cd $basedir 
    [ -d soft ] || mkdir soft 
    [ -d $deps ] || mkdir $deps

    download_package "$openssl_tar" "$openssl_url"
    build_openssl
    download_package "$ncurses_tar" "$ncurses_url"
    build_ncurses
    download_package "$libedit_tar" "$libedit_url"
    build_libedit
    download_package "$postgresql_tar" "$postgresql_url"
    download_package "$timescaledb_tar" "$timescaledb_url"
}


build_openssl() {

    cd "$basedir/soft"
    rm -rf openssl
    mkdir -p openssl
    tar xf "$openssl_tar" -C openssl --strip-components 1
    cd openssl
    logger info "Configuring openssl"
    ./Configure --prefix=/usr  --libdir=lib no-shared no-threads linux-x86_64 >>"$log" 2>>"$log"
    logger info "Building openssl"
    if ! make -j$numcpus >>"$log" 2>>"$log"; then
        logger error "Build openssl failed!"
    fi
    logger info "Installing openssl"
    if ! make DESTDIR="$deps" install_sw >>"$log" 2>>"$log"; then
        logger error "Install openssl failed!"
    fi
}

build_ncurses() {
    cd "$basedir/soft"
    rm -rf ncurses
    mkdir -p ncurses
    tar xf "$ncurses_tar" -C ncurses --strip-components 1
    cd ncurses

    logger info "Configuring ncurses"
    if ! ./configure --without-tests  --libdir=/usr/lib --prefix=/usr  --disable-shared --disable-stripping --with-terminfo-dirs=/etc/terminfo:/lib/terminfo:/usr/share/terminfo >>"$log" 2>>"$log"; then
        logger error "Configure ncurses failed!"
    fi

    logger info "Building ncurses"
    if ! make -j$numcpus >>"$log" 2>>"$log"; then
        logger error "Build ncurses failed!"
    fi

    logger info "Installing ncurses"
    if ! make DESTDIR="$deps" install >>"$log" 2>>"$log"; then
        logger error "Install ncurses failed!"
    fi
}

build_libedit() {
    cd "$basedir/soft"
    rm -rf libedit
    mkdir -p libedit
    tar xf "$libedit_tar" -C libedit --strip-components 1
    cd libedit

    logger info "Configuring libedit"
    LDFLAGS="-L$deps/usr/lib" CFLAGS="-I$deps/usr/include" ./configure  --libdir=/usr/lib --prefix=/usr  --disable-shared >>"$log" 2>>"$log"
    if [ "$?" != "0" ]; then
        logger error "Configure libedit failed!"
    fi

    logger info "Building libedit"
    if ! make -j$numcpus >>"$log" 2>>"$log"; then
        logger error "Build libedit failed!"
    fi

    logger info "Installing libedit"
    if ! make DESTDIR="$deps" install >>"$log" 2>>"$log"; then
        logger error "Install libedit failed!"
    fi
}


build_postgresql() {
    cd "$basedir/soft"
    rm -rf postgresql
    mkdir -p postgresql
    tar xf "$postgresql_tar" -C postgresql --strip-components 1
    cd postgresql

    export LDFLAGS="-L$deps/usr/lib -Wl,-rpath=\\$\$ORIGIN/../lib"
    export LDFLAGS_EX="$LDFLAGS"
    export CFLAGS="-I$deps/usr/include"

    logger info "Configuring postgresql"
    if ! ./configure  --libdir=/usr/lib --prefix=/usr --with-openssl --without-zlib --without-icu --with-readline  >>"$log" 2>>"$log"; then
        logger error "Configure failed!"
    fi

    logger info "Building postgresql"
    if ! make -j$numcpus >>"$log" 2>>"$log"; then
        logger error "Build failed!"
    fi

    logger info "Installing postgresql"
    rm -rf "$dist"
    if ! make DESTDIR="$dist" install >>"$log" 2>>"$log"; then
        logger error "Install failed!"
    fi
}
build_timescaledb(){
    cd "$basedir/soft"
    rm -rf timescaledb
    mkdir -p timescaledb 
    tar xf $timescaledb_tar -C timescaledb --strip-components 1
    cd timescaledb 
    logger info "Configuring timescaledb"
    if ! ./bootstrap -DPG_CONFIG=$dist/usr/bin/pg_config -DUSE_OPENSSL=0 >>"$log" 2>>"$log"; then
        logger error "Configure timescaledb failed!"
    fi
    cd ./build
    logger info "Building timescaledb"
    if ! make -j $numcpus >>"$log" 2>>"$log"; then
        logger error "Build timescaledb failed!"
    fi
    logger info "Installing timescaledb"
    if ! make DESTDIR="$dist" install >>"$log" 2>>"$log"; then
        logger error "Install timescaledb failed!"
    fi
}

package_postgresql() {
    logger info "Packaging postgresql"
    cd "$dist"
    
    # 验证 timescaledb 扩展文件是否存在
    if [ ! -f "usr/share/postgresql/extension/timescaledb.control" ]; then
        logger error "TimescaleDB extension not found in package! Check build logs."
    fi
    logger info "Verified: TimescaleDB extension included"
    
    # 重新组织目录结构
    # 1. 将 lib/postgresql/* 移到 lib/
    if [ -d "usr/lib/postgresql" ]; then
        mv usr/lib/postgresql/* usr/lib/ 2>/dev/null || true
        rmdir usr/lib/postgresql 2>/dev/null || true
    fi
    
    # 2. 将 share/postgresql/extension/* 移到 share/extension/
    if [ -d "usr/share/postgresql/extension" ]; then
        mkdir -p usr/share/extension
        mv usr/share/postgresql/extension/* usr/share/extension/
    fi
    
    # 3. 清理其他 postgresql 子目录内容但保留需要的
    if [ -d "usr/share/postgresql" ]; then
        # 保留必要的文件到 share/ 根目录
        find usr/share/postgresql -maxdepth 1 -type f -exec mv {} usr/share/ \;
        # 保留 timezone 等重要目录
        for dir in timezone tsearch_data; do
            if [ -d "usr/share/postgresql/$dir" ]; then
                mv "usr/share/postgresql/$dir" usr/share/
            fi
        done
        rm -rf usr/share/postgresql
    fi
    
    rm -rf usr/include
    strip usr/bin/* 2>/dev/null || true
    find usr -name \*.so\* -exec strip {} \; 2>/dev/null || true
    find usr -name \*.a -exec rm -f {} \;
    
    # 直接打包 usr 目录内的内容到 tar 根目录
    cd usr
    tar czf ../pgsql.tar.gz .
    cd ..
    logger info "Package created at: $(pwd)/pgsql.tar.gz"
    
    # 显示目录结构
    logger info "Package structure:"
    tar tzf pgsql.tar.gz | grep -E "^(bin|lib|share)/" | head -20
    
    # 显示 timescaledb 相关文件
    logger info "TimescaleDB files in package:"
    tar tzf pgsql.tar.gz | grep -i timescale | head -10
}

build_download_plan
prepare_package
build_postgresql
build_timescaledb
package_postgresql



