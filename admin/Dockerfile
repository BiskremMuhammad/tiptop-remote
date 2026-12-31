# Build from the root of the repository: docker build -f admin/Dockerfile .
# Both images are pinned to their exact content, the same as in server/Dockerfile. Dependabot raises them.
FROM rust:1-slim-trixie@sha256:ad7ede69a91f2774ba938f9beeb7971568f056854f269b7be7b27cfb4d72062e AS build
WORKDIR /src
COPY design/icon/icon-small.svg design/icon/
COPY admin admin
RUN cd admin && cargo build --release --locked && mkdir /data

FROM gcr.io/distroless/cc-debian13:nonroot@sha256:147226966a55b5d45e282d5c504872f2b0abcc2ef2a3a7eba44f8e175f872bdd
COPY --from=build /src/admin/target/release/tiptop-admin /
COPY --from=build --chown=nonroot:nonroot /data /data
ENV ADMIN_LISTEN=0.0.0.0:8080 ADMIN_DATABASE=/data/admin.db
VOLUME /data
# Which build this is, for /health.
ARG BUILD=
ENV ADMIN_BUILD=$BUILD
LABEL org.opencontainers.image.title=tiptop-admin org.opencontainers.image.source=https://github.com/BiskremMuhammad/tiptop-remote
EXPOSE 8080
ENTRYPOINT ["/tiptop-admin"]
