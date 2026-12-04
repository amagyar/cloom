# syntax=docker/dockerfile:1
# cloom-runner: the Loom SDK (hrx-loom) and nothing else.
#
# One Dockerfile, one tag per SDK version:
#   docker build --build-arg SDK_VERSION=0.2.0 -t cloom-runner:0.2.0 .
#   scripts/build.sh                       builds every supported tag
ARG BASE_IMAGE=ubuntu:24.04

FROM ${BASE_IMAGE}

# The SDK needs glibc 2.39+ and Python 3.12+; Ubuntu 24.04 is its documented baseline.
ARG SDK_VERSION=0.2.0
ARG VCS_URL=https://github.com/amagyar/cloom
ARG VCS_REF=

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# curl: the compose health check. ca-certificates: PyPI, Hugging Face and GitHub over TLS.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      python3.12 \
      python3.12-venv \
 && rm -rf /var/lib/apt/lists/*

# The SDK lives at a path that is identical across SDK versions, so other images
# and scripts can build on this one without per-version changes.
RUN python3.12 -m venv /opt/loom/.venv \
 && /opt/loom/.venv/bin/pip install --no-cache-dir "hrx-loom[hf]==${SDK_VERSION}" \
 && /opt/loom/.venv/bin/python -c "import importlib.metadata as m, sys; sys.exit(0 if m.version('hrx-loom') == '${SDK_VERSION}' else sys.exit('installed hrx-loom ' + m.version('hrx-loom') + ' but wanted ${SDK_VERSION}'))"

ENV PATH="/opt/loom/.venv/bin:${PATH}" \
    LOOM_SDK_VERSION=${SDK_VERSION}

# Fail the build rather than ship a wheel that cannot run on this base.
RUN loom-serve --help >/dev/null \
 && loom-run --list_drivers | grep -qw amdgpu

COPY docker/entrypoint.sh /usr/local/bin/cloom-runner
RUN chmod 0755 /usr/local/bin/cloom-runner

# The server runs as a non-root user. Device access comes from the render and video
# groups: the ones created here suit a plain `docker run`; the compose project adds the
# host's own group ids at run time, because device nodes carry the host's ids.
# The base image's default `ubuntu` user is unused here; loom takes over uid 1000.
RUN userdel --remove ubuntu 2>/dev/null || true; \
    groupdel ubuntu 2>/dev/null || true; \
    (groupadd --gid 104 render 2>/dev/null || groupadd render) \
 && useradd --uid 1000 --user-group --home-dir /home/loom --shell /usr/sbin/nologin loom \
 && usermod -aG render,video loom \
 && mkdir -p /data \
 && chown loom:loom /data

WORKDIR /data

LABEL org.opencontainers.image.title="cloom-runner" \
      org.opencontainers.image.description="AMD Loom (hrx-loom) SDK: fetch and serve Loom model packages through loom-serve" \
      org.opencontainers.image.version="${SDK_VERSION}" \
      org.opencontainers.image.source="${VCS_URL}" \
      org.opencontainers.image.revision="${VCS_REF}"

USER loom

ENTRYPOINT ["cloom-runner"]
CMD ["serve"]
