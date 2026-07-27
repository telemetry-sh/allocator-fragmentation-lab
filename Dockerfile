FROM alpine:3.22 AS build

WORKDIR /src
RUN apk add --no-cache make zig=0.14.1-r0
COPY Makefile build.zig build.zig.zon ./
COPY src ./src
RUN make build

FROM alpine:3.22

RUN addgroup -S lab \
    && adduser -S -G lab -u 10001 lab
WORKDIR /app
COPY --from=build /src/build/allocator-fragmentation-lab /app/allocator-fragmentation-lab
COPY public /app/public
ENV PORT=8080
ENV HOST=0.0.0.0
EXPOSE 8080
USER lab
ENTRYPOINT ["/app/allocator-fragmentation-lab"]
