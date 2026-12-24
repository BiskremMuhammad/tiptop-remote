# Build from the root of the repository: docker build -f server/Dockerfile .
# Both images are pinned to their exact content. Dependabot raises them, and any change to this file makes a new build.
FROM rust:1-slim-trixie@sha256:ad7ede69a91f2774ba938f9beeb7971568f056854f269b7be7b27cfb4d72062e AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY packages/account packages/account
COPY packages/engine packages/engine
COPY server server
RUN cargo build --release --locked -p tiptop-server && mkdir /data

FROM gcr.io/distroless/cc-debian13:nonroot@sha256:147226966a55b5d45e282d5c504872f2b0abcc2ef2a3a7eba44f8e175f872bdd
COPY --from=build /src/target/release/tiptop-server /
COPY --from=build --chown=nonroot:nonroot /data /data
ENV TIPTOP_LISTEN=0.0.0.0:8080 TIPTOP_DATABASE=/data/tiptop.db
VOLUME /data
# Which build this is, for /v1/health.
ARG BUILD=
ENV TIPTOP_BUILD=$BUILD
LABEL org.opencontainers.image.title=tiptop-server org.opencontainers.image.source=https://github.com/BiskremMuhammad/tiptop-remote
EXPOSE 8080
ENTRYPOINT ["/tiptop-server"]
