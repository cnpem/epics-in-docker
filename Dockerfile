ARG DEBIAN_VERSION=13.7

FROM ghcr.io/cnpem/lnls-debian-epics-7:v0.18.1-dev AS build-image

FROM debian:${DEBIAN_VERSION}-slim AS base

ARG DEBIAN_VERSION

ARG RUNDIR
ARG ENTRYPOINT=/usr/local/bin/lnls-run
ARG RUNTIME_PACKAGES
ARG RUNTIME_TAR_PACKAGES
ARG RUNTIME_PIP_PACKAGES
ARG RUNTIME_SDK_INSTALL

ARG PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ENV PATH=$PATH
ENV DEBIAN_FRONTEND=noninteractive

LABEL br.lnls.epics-in-docker.version="v0.18.1-dev"
LABEL br.lnls.epics-in-docker.debian.version=${DEBIAN_VERSION}
LABEL br.lnls.procserv.supported-features.oneshot="true"

COPY --from=build-image /etc/apt/apt.conf.d/90-disable-sandbox.conf /etc/apt/apt.conf.d/90-disable-sandbox.conf

RUN apt-get update -y && \
    apt-get install -y --no-install-recommends \
        libevent-pthreads-2.1-7 \
        libreadline8 \
        libtirpc3 \
        busybox \
        netcat-openbsd \
        procserv \
        $([ -n "$RUNTIME_TAR_PACKAGES" ] && echo libarchive-tools) \
        $([ -n "$RUNTIME_PIP_PACKAGES" ] && echo pip) \
        $RUNTIME_PACKAGES && \
    busybox --install && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

COPY --from=build-image /usr/local/bin/lnls-get-n-unpack /usr/local/bin/lnls-get-n-unpack
RUN lnls-get-n-unpack -r $RUNTIME_TAR_PACKAGES && \
    ldconfig
RUN if [ -n "$RUNTIME_PIP_PACKAGES" ]; then \
        pip install --break-system-packages $RUNTIME_PIP_PACKAGES; \
    fi

RUN --mount=type=bind,source=.,target=/tmp/context,readonly \
    if [ -n "$RUNTIME_SDK_INSTALL" ]; then \
        mkdir -p /tmp/sdk-install; \
        cp -a /tmp/context/. /tmp/sdk-install/; \
        cd /tmp/sdk-install; \
        $RUNTIME_SDK_INSTALL; \
    fi

WORKDIR ${RUNDIR}

RUN ln -s ${ENTRYPOINT} ./entrypoint

ENTRYPOINT ["./entrypoint"]


FROM build-image AS pruned-build

ARG APP_DIRS
ARG RUNDIR
ARG SKIP_PRUNE

RUN if [ "$SKIP_PRUNE" != 1 ]; then lnls-prune-artifacts ${APP_DIRS} ${RUNDIR}; fi
RUN lnls-clean-up


FROM base AS no-build

ARG SKIP_PRUNE
ARG APP_DIRS
ARG RUNDIR

LABEL br.lnls.epics-in-docker.skip-prune=${SKIP_PRUNE}
LABEL br.lnls.epics-in-docker.app-dirs=${APP_DIRS}
LABEL br.lnls.epics-in-docker.rundir=${RUNDIR}
LABEL br.lnls.epics-in-docker.target="no-build"

COPY --from=pruned-build /opt /opt
COPY --from=pruned-build /usr/local /usr/local

RUN ldconfig

FROM build-image AS build-stage

ARG REPO_SOURCE_DIR
ARG REPONAME
ARG BUILD_PACKAGES
ARG BUILD_TAR_PACKAGES
ARG BUILD_SDK_INSTALL

RUN if [ -n "$BUILD_PACKAGES" ]; then \
        apt-get update && \
        apt-get install -y --no-install-recommends $BUILD_PACKAGES; \
    fi
RUN lnls-get-n-unpack -r $BUILD_TAR_PACKAGES && \
    ldconfig

RUN --mount=type=bind,source=.,target=/tmp/context,readonly \
    if [ -n "$BUILD_SDK_INSTALL" ]; then \
        mkdir -p /tmp/sdk-install; \
        cp -a /tmp/context/. /tmp/sdk-install/; \
        cd /tmp/sdk-install; \
        $BUILD_SDK_INSTALL; \
    fi

WORKDIR /opt/${REPONAME}

COPY ./${REPO_SOURCE_DIR} .

ARG JOBS=1
ARG IS_MODULE
ARG MODULE_NAME
ARG IOC_CREATE
ARG IOC_LIBS
ARG IOC_DBDS
ARG IOC_DBS
ARG IOC_CMDS
ARG IS_IOC_AREADETECTOR

RUN if [ "$IS_MODULE" = 1 ]; then lnls-build-module; fi

RUN if [ "$IS_MODULE" = 1 ] || [ "$IOC_CREATE" = 1 ]; then lnls-create-ioc; fi

RUN cp $EPICS_RELEASE_FILE configure/RELEASE


FROM build-stage AS dynamic-build

ARG JOBS=1
ARG APP_DIRS
ARG RUNDIR
ARG SKIP_TESTS
ARG SKIP_PRUNE

RUN lnls-build-ioc

RUN if [ "$SKIP_PRUNE" != 1 ]; then lnls-prune-artifacts ${APP_DIRS} ${PWD} ${RUNDIR}; fi
RUN lnls-clean-up


FROM base AS dynamic-link

ARG SKIP_PRUNE
ARG APP_DIRS
ARG RUNDIR

LABEL br.lnls.epics-in-docker.skip-prune=${SKIP_PRUNE}
LABEL br.lnls.epics-in-docker.app-dirs=${APP_DIRS}
LABEL br.lnls.epics-in-docker.rundir=${RUNDIR}
LABEL br.lnls.epics-in-docker.target="dynamic-link"

COPY --from=dynamic-build /opt /opt
COPY --from=dynamic-build /usr/local /usr/local

RUN ldconfig

FROM build-stage AS static-build

ARG JOBS=1
ARG RUNDIR
ARG SKIP_TESTS

RUN echo STATIC_BUILD=YES >> configure/CONFIG_SITE

RUN lnls-build-ioc
RUN lnls-clean-up


FROM base AS static-link

ARG REPONAME

LABEL br.lnls.epics-in-docker.target="static-link"

COPY --from=static-build /opt/${REPONAME} /opt/${REPONAME}
COPY --from=static-build /usr/local /usr/local

RUN ldconfig
