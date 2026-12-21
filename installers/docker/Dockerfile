# lazysite in one container serving many sites: nginx, and for each site its
# one-rule FastCGI pool and its persistent runtime (lazysited) (SM1233, SM1361;
# rulings 201, 205, 208, 210). Built LOCALLY from the release tarball - there is
# no registry image and nothing is pushed:
#
#   tar xzf lazysite-X.Y.Z.tar.gz
#   cd lazysite-X.Y.Z/installers/docker
#   docker compose build
#
# The build context is the unpacked tarball (compose.yaml sets it to ../..), so
# what is built is exactly the release: the engine payload, install.pl and the
# release-manifest.json install.pl reads. Debian trixie is the base because it is
# what the .debs target (debian/control Depends).
#
# THE SPLIT. The engine and its extensions are the image, read-only, and every
# site runs them (install.pl --engine shared: no engine copy in a site). The
# sites are folders in one parent volume (compose.yaml), listed in its
# sites.conf, and install.pl lays each one there at its first start, which is its
# first request (SM1477; entrypoint.sh). Nothing is installed into the volume at build time, so an
# image upgrade never overwrites a site's data.
FROM debian:trixie-slim

ARG DEBIAN_FRONTEND=noninteractive

# The engine's hard requirements and the modules behind the stock manager
# features are the debian/control Depends and Recommends of lazysite-common;
# libfcgi-perl and libfcgi-procmanager-perl are the pool. curl is the
# healthcheck's and `lazysite-sites status`'s; git is content history's
# (Lazysite::Git, SM085): without it the feature cannot be turned on, so the
# image installs it, Debian's own, unpinned. t/lint/563 holds the list to the
# programs the engine runs.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        libarchive-zip-perl \
        libcryptx-perl \
        libfcgi-perl \
        libfcgi-procmanager-perl \
        libio-socket-ssl-perl \
        libnet-dns-perl \
        libtemplate-perl \
        libtext-multimarkdown-perl \
        liburi-perl \
        libwww-perl \
        nginx \
        perl \
        tzdata \
        util-linux \
    && rm -rf /var/lib/apt/lists/*

# The release, where the .debs put the engine payload, root-owned: no process in
# the container can change it. install.pl reads its release-manifest.json from
# beside itself.
COPY . /usr/share/lazysite

# SM1547: the release-manifest.json install.pl reads. A release tarball carries it; a checkout
# (the smoke test builds from one) does not, and install.pl then makes one in memory from the
# tree at every site's first start - which refuses the three files added below (SHARED-ENGINE
# and the two endpoint links), so every site was refused and answered 503. Made here, from the
# tree as it was copied and before those three are added, once.
RUN if [ ! -f /usr/share/lazysite/release-manifest.json ]; then \
        perl /usr/share/lazysite/tools/build-manifest.pl --staged /usr/share/lazysite --out /usr/share/lazysite/release-manifest.json; \
    fi

# The shared engine (SM1361):
#   - the marker that makes it one. Lazysite::Extensions reads it: only the
#     image's own extensions run, and a site's extension file is refused by
#     name (ruling 210); install.pl reads it: a new site holds no engine copy.
#     t/lint/392 holds the name;
#   - the CGIs executable, as install.pl would leave a cgi-bin;
#   - the extension endpoints the front door relays to by name, linked beside
#     the CGIs, as install.pl links them into a cgi-bin (endpoint_links;
#     t/tools/210 holds the list).
RUN printf 'this engine is shared and read-only (SM1361)\n' > /usr/share/lazysite/SHARED-ENGINE \
    && chmod 0755 /usr/share/lazysite/lazysite-*.pl /usr/share/lazysite/extensions/*.pl \
        /usr/share/lazysite/installers/docker/entrypoint.sh /usr/share/lazysite/installers/docker/lazysite-sites \
        /usr/share/lazysite/installers/docker/lazysite-waker /usr/share/lazysite/installers/docker/lazysite-spawn \
    && ln -s extensions/form-handler.pl /usr/share/lazysite/form-handler.pl \
    && ln -s extensions/payment-demo.pl /usr/share/lazysite/payment-demo.pl \
    && ln -s /usr/share/lazysite/installers/docker/entrypoint.sh /usr/local/bin/lazysite-entrypoint \
    && ln -s /usr/share/lazysite/installers/docker/lazysite-sites /usr/local/bin/lazysite-sites

COPY installers/docker/nginx.conf /etc/nginx/nginx.conf

# EACH SITE IS ITS OWN UNIX USER (SM1361 R1; rulings 359-362): a numeric uid from
# /srv/sites/uids.conf (20000-59999, gid = uid, no passwd entry: the root filesystem is
# read-only), made by lazysite-spawn. Nothing here makes a site's user.
#
# The web server's user is the one user made in the image: nginx and the waker run as it
# (lazysite-spawn front), and each site's socket is its own uid's, in this group, 0660.
# A fixed uid and gid, below the sites' range, so they are the same in every build and
# the volume never holds a file of a uid that moved. The sites never join this group.
RUN groupadd --gid 19000 lazysite-front \
    && useradd --uid 19000 --gid 19000 --no-create-home --home-dir /nonexistent \
        --shell /usr/sbin/nologin lazysite-front

# The parent volume's mount point exists and belongs to root HERE, so that a new named
# volume mounted over it takes that ownership; 0711, so a site passes through it and
# nothing lists it (the supervisor makes an older volume the same at its start).
RUN mkdir -p /srv/sites /run/lazysite /tmp/nginx \
    && chown root:lazysite-front /srv/sites /run/lazysite /tmp/nginx \
    && chmod 0711 /srv/sites \
    && chmod 2770 /run/lazysite /tmp/nginx

# The one process that is root: the supervisor, and the spawner it goes through. Its
# group is the web server's, so it shares the run directory with the waker and nginx,
# and holds only the four capabilities compose gives it (SETUID, SETGID, CHOWN, FOWNER;
# no DAC_OVERRIDE): it reads a site's folder only through the site's own group. It reads
# nothing inside a site. Every site's code, nginx and the waker run as another user.
USER 0:19000
WORKDIR /srv/sites

# TLS is the operator's proxy's job (ruling 205): this listens on plain 8080.
EXPOSE 8080

# Healthy while nginx answers AND has loaded a server block for every listed site (SM1623: the
# health location answers 503 until the supervisor's ready file exists). A site that is not
# serving is named by `lazysite-sites status`, never by this (ruling 208).
HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --retries=3 \
    CMD curl -fsS -o /dev/null http://127.0.0.1:8080/lazysite-health || exit 1

STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/bin/lazysite-entrypoint"]
CMD ["run"]
