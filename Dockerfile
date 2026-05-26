#
# MySQL 5.7.44 ARM64 (aarch64) Docker Image
# Based on official Dockerfile.oracle, replacing pre-built RPM with source compilation
#
# Build:  docker build -t mysql:5.7.44-arm64 .
# Run:    docker run -d --name mysql57 -e MYSQL_ROOT_PASSWORD=123456 -p 3306:3306 mysql:5.7.44-arm64
#

# ============================================================
# Stage 1: Build MySQL from source (this replaces the official's yum install)
# ============================================================
FROM ubuntu:24.04 AS builder

ENV MYSQL_VERSION=5.7.44
ENV MYSQL_SRC_DIR=/usr/local/src/mysql-${MYSQL_VERSION}

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential cmake wget ca-certificates \
        bison libncurses5-dev libssl-dev libaio-dev \
        libnuma-dev zlib1g-dev libtirpc-dev pkg-config \
    && rm -rf /var/lib/apt/lists/*

RUN wget -q "https://cdn.mysql.com/archives/mysql-${MYSQL_VERSION%.*}/mysql-${MYSQL_VERSION}.tar.gz" \
         -O /tmp/mysql.tar.gz \
    && tar xzf /tmp/mysql.tar.gz -C /usr/local/src \
    && rm /tmp/mysql.tar.gz

WORKDIR ${MYSQL_SRC_DIR}/build

RUN cmake .. \
        -DCMAKE_C_FLAGS="-I/usr/include/tirpc" \
        -DCMAKE_CXX_FLAGS="-I/usr/include/tirpc" \
        -DCMAKE_INSTALL_PREFIX=/usr/local/mysql \
        -DMYSQL_DATADIR=/var/lib/mysql \
        -DSYSCONFDIR=/etc/mysql \
        -DDEFAULT_CHARSET=utf8mb4 \
        -DDEFAULT_COLLATION=utf8mb4_general_ci \
        -DWITH_SSL=system \
        -DWITH_ZLIB=system \
        -DWITH_INNOBASE_STORAGE_ENGINE=1 \
        -DWITH_PARTITION_STORAGE_ENGINE=1 \
        -DWITH_ARCHIVE_STORAGE_ENGINE=1 \
        -DWITH_BLACKHOLE_STORAGE_ENGINE=1 \
        -DWITH_FEDERATED_STORAGE_ENGINE=1 \
        -DWITH_PERFSCHEMA_STORAGE_ENGINE=1 \
        -DWITH_EMBEDDED_SERVER=OFF \
        -DWITH_UNIT_TESTS=OFF \
        -DWITH_DEBUG=0 \
        -DCMAKE_BUILD_TYPE=Release \
        -DMYSQL_MAINTAINER_MODE=0 \
        -DDOWNLOAD_BOOST=1 \
        -DWITH_BOOST=${MYSQL_SRC_DIR}/boost \
    && make -j$(nproc) \
    && make install

RUN strip /usr/local/mysql/bin/* /usr/local/mysql/lib/*.so.* 2>/dev/null || true

# ============================================================
# Stage 2: Runtime image (following official Dockerfile.oracle structure)
# ============================================================
FROM ubuntu:24.04

# --- 以下严格对齐官方 Dockerfile.oracle ---

RUN set -eux; \
	groupadd --system --gid 999 mysql; \
	useradd --system --uid 999 --gid 999 --home-dir /var/lib/mysql --no-create-home mysql

# Install runtime dependencies first (curl/gnupg needed for gosu install below)
RUN set -eux; \
	apt-get update && apt-get install -y --no-install-recommends \
		bzip2 \
		gzip \
		openssl \
		xz-utils \
		zstd \
		pwgen \
		perl \
		gawk \
		curl \
		ca-certificates \
		gnupg \
		libaio1t64 \
		libnuma1 \
		libssl3t64 \
	&& rm -rf /var/lib/apt/lists/*

# add gosu for easy step-down from root
# https://github.com/tianon/gosu/releases
ENV GOSU_VERSION=1.17
RUN set -eux; \
	arch="$(uname -m)"; \
	case "$arch" in \
		aarch64) gosuArch='arm64' ;; \
		x86_64) gosuArch='amd64' ;; \
		*) echo >&2 "error: unsupported architecture: '$arch'"; exit 1 ;; \
	esac; \
	curl -fL -o /usr/local/bin/gosu.asc "https://github.com/tianon/gosu/releases/download/$GOSU_VERSION/gosu-$gosuArch.asc"; \
	curl -fL -o /usr/local/bin/gosu "https://github.com/tianon/gosu/releases/download/$GOSU_VERSION/gosu-$gosuArch"; \
	export GNUPGHOME="$(mktemp -d)"; \
	gpg --batch --keyserver hkps://keys.openpgp.org --recv-keys B42F6819007F00F88E364FD4036A9C25BF357DD4; \
	gpg --batch --verify /usr/local/bin/gosu.asc /usr/local/bin/gosu; \
	rm -rf "$GNUPGHOME" /usr/local/bin/gosu.asc; \
	chmod +x /usr/local/bin/gosu; \
	gosu --version; \
	gosu nobody true

ENV MYSQL_MAJOR=5.7
ENV MYSQL_VERSION=5.7.44

# Copy compiled MySQL from builder (replaces official's yum install mysql-community-server-minimal)
COPY --from=builder /usr/local/mysql /usr/local/mysql
ENV PATH=/usr/local/mysql/bin:$PATH

# Setup my.cnf (matching official's post-install configuration)
# Official: fix socket path, add !includedir, comment out bind-address/log
RUN set -eux; \
	mkdir -p /etc/mysql/conf.d /etc/mysql/mysql.conf.d; \
	echo '[mysqld]' > /etc/mysql/my.cnf; \
	echo 'skip-host-cache' >> /etc/mysql/my.cnf; \
	echo 'skip-name-resolve' >> /etc/mysql/my.cnf; \
	echo 'datadir=/var/lib/mysql' >> /etc/mysql/my.cnf; \
	echo 'socket=/var/run/mysqld/mysqld.sock' >> /etc/mysql/my.cnf; \
	echo '' >> /etc/mysql/my.cnf; \
	echo '[client]' >> /etc/mysql/my.cnf; \
	echo 'socket=/var/run/mysqld/mysqld.sock' >> /etc/mysql/my.cnf; \
	echo '' >> /etc/mysql/my.cnf; \
	echo '!includedir /etc/mysql/conf.d/' >> /etc/mysql/my.cnf; \
	echo '!includedir /etc/mysql/mysql.conf.d/' >> /etc/mysql/my.cnf

# ensure these directories exist and have useful permissions (from official)
RUN set -eux; \
	mkdir -p /var/lib/mysql /var/run/mysqld /docker-entrypoint-initdb.d; \
	chown mysql:mysql /var/lib/mysql /var/run/mysqld; \
	chmod 1777 /var/lib/mysql /var/run/mysqld; \
	\
	mysqld --version; \
	mysql --version

VOLUME /var/lib/mysql

COPY docker-entrypoint.sh /usr/local/bin/
RUN ln -s usr/local/bin/docker-entrypoint.sh /entrypoint.sh # backwards compat
ENTRYPOINT ["docker-entrypoint.sh"]

EXPOSE 3306 33060
CMD ["mysqld"]
