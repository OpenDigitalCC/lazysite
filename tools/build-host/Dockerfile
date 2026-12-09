# lazysite's BUILD IMAGE: every tool the suite, the release gate, per-file coverage, the
# bench capture and the soak tier run with. The container host (aidev-ctr-1) carries none of
# them; adding a tool is an edit to this file and `image-build` (docs/development.md, "The
# build host and its image"), never a machine remake.
#
# Built by tools/build-host/bin/image-build with the build context tools/build-host/ plus
# a debs/ directory holding the tenant's two Debian packages. The tests run in it as the
# non-root user `build` (uid 1000).
#
# WHERE EACH GROUP OF PACKAGES CAME FROM (t/lint/913 holds the "not installed" skip reasons
# of the suite to this file):
#   1. debian/control, Depends and Recommends of lazysite-common: perl, libtemplate-perl,
#      libtext-multimarkdown-perl, libfcgi-perl, libfcgi-procmanager-perl, libarchive-zip-perl,
#      libwww-perl, liburi-perl, libio-socket-ssl-perl, libnet-dns-perl, libcryptx-perl,
#      tzdata, git. Suggests: libnet-xmpp-perl (a test requires Net::XMPP).
#      And the optional modules install.pl's print_dep_check names: libtemplate-plugin-json-escape-perl
#      (the starter's search index; without it /search-index answers its raw template).
#   2. debian/control, Recommends of lazysite-nginx and lazysite-apache: nginx, fcgiwrap,
#      apache2 (the suite's apache tests skip without it); lazysite-hestia Depends: sudo.
#   3. debian/control Build-Depends and tools/build-deb.sh, tools/build-apt-repo.sh,
#      tools/release.sh (dpkg-buildpackage, apt-ftparchive, gpg, fakeroot): debhelper,
#      dpkg-dev, fakeroot, apt-utils, gnupg, make.
#   4. installers/docker/Dockerfile (the product image): ca-certificates, curl, util-linux,
#      tzdata, git. The docker CLI is not here: the docker smoke runs on the host.
#   5. The tests' skip reasons (grep t/ for skip_all, "not installed", command -v, require):
#        node (nodejs)                      many t/unit/ page-script tests
#        DBI, DBD::SQLite, YAML::PP         the data layer ("DBI/DBD::SQLite/YAML::PP not available")
#        HTTP::Daemon, LWP, Text::CSV, XML::LibXML, PPI, DateTime, DateTime::TimeZone,
#        Authen::SASL, Cpanel::JSON::XS, Net::SSLeay   `require` / `use` in t/ and tools/
#        strace, shellcheck, openssl, curl, taskset/setsid/flock (util-linux), sqlite3, zip
#        chromium                           t/unit/lib/198 and t/unit/manager/204 (real browser)
#        apache2-utils                      apache harness (t/lib/ApacheHarness.pm)
#   6. docs and the tool lints: perltidy and libperl-critic-perl (t/lint/06, 02, and the
#      release.sh tool check), shellcheck (t/lint/07). Debian's own, unpinned: no lint
#      names a version.
#   7. tools/coverage.sh, tools/coverage-per-file.sh: libdevel-cover-perl (Devel::Cover).
#   8. the md-to-pdf path (extensions/pandoc.pl, t/unit/extensions/41, 44): pandoc,
#      texlive-xetex, texlive-latex-recommended, texlive-fonts-recommended, lmodern,
#      fonts-dejavu, chromium, fonts-open-sans (the font pandoc-wrapper's plain brand names;
#      1.2.9 only recommended it; named here as well, since this image installs no recommends). The converter itself, md-to-pdf, is the tenant's
#      pandoc-wrapper.
#   9. FROM THE TENANT, NOT DEBIAN: pandoc-wrapper (1.2.10) and libodoo-oom-perl (0.61),
#      every *.deb in the build context's debs/, installed with apt so their dependencies
#      resolve. image-build refuses to build when either is missing.
#
# A skip reason that is deliberately not met here is allow-listed, with its reason, in
# t/lint/913-the-build-image-installs-what-the-suite-skips-without.t.
ARG BASE=debian:13
FROM ${BASE}

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        apache2 \
        apache2-utils \
        apt-utils \
        build-essential \
        ca-certificates \
        chromium \
        coreutils \
        curl \
        debhelper \
        diffutils \
        dpkg-dev \
        fakeroot \
        fcgiwrap \
        file \
        fonts-dejavu \
        fonts-open-sans \
        git \
        gnupg \
        libarchive-zip-perl \
        libauthen-sasl-perl \
        libcpanel-json-xs-perl \
        libcryptx-perl \
        libdatetime-perl \
        libdatetime-timezone-perl \
        libdbd-sqlite3-perl \
        libdbi-perl \
        libdevel-cover-perl \
        libfcgi-perl \
        libfcgi-procmanager-perl \
        libhttp-daemon-perl \
        libio-socket-ssl-perl \
        libnet-dns-perl \
        libnet-ssleay-perl \
        libnet-xmpp-perl \
        libperl-critic-perl \
        libppi-perl \
        libtemplate-perl \
        libtemplate-plugin-json-escape-perl \
        libtext-csv-perl \
        libtext-multimarkdown-perl \
        liburi-perl \
        libwww-perl \
        libxml-libxml-perl \
        libyaml-pp-perl \
        lmodern \
        locales \
        nginx \
        nodejs \
        openssl \
        pandoc \
        patch \
        perl \
        perltidy \
        procps \
        shellcheck \
        sqlite3 \
        strace \
        sudo \
        texlive-fonts-recommended \
        texlive-latex-recommended \
        texlive-xetex \
        tzdata \
        unzip \
        util-linux \
        zip \
    && rm -rf /var/lib/apt/lists/*

# The tenant's packages (pandoc-wrapper, libodoo-oom-perl): any *.deb in debs/, through apt
# so that what they depend on resolves. The directory exists even when empty (image-build
# makes it); the checks at the end of this step fail the build when md-to-pdf or OOM is missing.
COPY debs/ /tmp/debs/
RUN apt-get update \
    && if ls /tmp/debs/*.deb > /dev/null 2>&1; then \
         apt-get install -y --no-install-recommends /tmp/debs/*.deb; \
       fi \
    && rm -rf /var/lib/apt/lists/* /tmp/debs \
    && command -v md-to-pdf > /dev/null \
    && perl -MOdoo::Error -e 1

# The suite is run by a user, never root (tests that need root are not run as root). `build`
# has a second group because two install tests (t/tools/94, 621) need a supplementary group
# to discriminate the two ownership mechanisms. A bind-mounted checkout belongs to another
# uid inside this container, so git is told to trust every directory.
RUN groupadd --gid 1000 build \
    && groupadd --gid 1001 build-aux \
    && useradd --uid 1000 --gid 1000 --groups 1001 --create-home --shell /bin/bash build \
    && git config --system --add safe.directory '*' \
    && git config --system user.email build@aidev.internal \
    && git config --system user.name build \
    && sed -i 's/^# *en_GB.UTF-8/en_GB.UTF-8/; s/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen \
    && locale-gen

COPY lazysite-tool-versions /usr/local/bin/lazysite-tool-versions
RUN chmod 0755 /usr/local/bin/lazysite-tool-versions

ENV LANG=C.UTF-8 \
    HOME=/home/build
USER build
WORKDIR /home/build
