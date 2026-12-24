# Build from the root of the repository: docker build -f server/Dockerfile .
FROM rust:1-slim-trixie AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY packages/account packages/account
COPY packages/engine packages/engine
COPY server server
RUN cargo build --release --locked -p tiptop-server && mkdir /data

FROM gcr.io/distroless/cc-debian13:nonroot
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
