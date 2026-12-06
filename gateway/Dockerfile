FROM rust:1-bookworm AS build
# btleplug (Bluetooth qua BlueZ/D-Bus, máy lọc nước) cần libdbus khi build.
RUN apt-get update && apt-get install -y --no-install-recommends libdbus-1-dev pkg-config && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY src src
RUN cargo build --release --locked

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libdbus-1-3 \
    && rm -rf /var/lib/apt/lists/* && useradd -r -u 10001 app && mkdir /data && chown 10001 /data
COPY --from=build /app/target/release/smart-gateway /usr/local/bin/smart-gateway
USER app
CMD ["smart-gateway"]
