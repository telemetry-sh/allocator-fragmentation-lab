# Allocator Fragmentation Lab

The heap was freed. RSS stayed high.

This deterministic Zig simulator shows why deallocating objects does not
necessarily return resident pages to the operating system. The same seeded mix
of small and large, short- and long-lived allocations is replayed through four
policies:

- **Mixed-lifetime heap** interleaves every size and lifetime in one heap.
- **Segregated pools** separate size classes and lifetime hints.
- **Request arenas** release request-scoped allocations as one lifetime group.
- **RSS-bounded recycling** restarts one mixed-heap worker after it crosses its
  resident-memory budget.

With the default workload, the mixed heap reaches roughly 382 MiB RSS while
holding about 27 MiB of peak live data. Request arenas keep the modeled peak
near 95 MiB. Recycling caps the worker pool near its 256 MiB budget, but causes
seven cold starts and impacts modeled requests.

## Technology

- Zig 0.14.1 analytical model and dependency-free HTTP server
- Vanilla HTML, CSS, JavaScript, and Canvas interface
- Native Zig tests plus live HTTP integration tests
- Verified Zig toolchain download in CI
- Multi-stage Alpine container with a non-root runtime
- No application package dependencies

## Run it

Requires Zig 0.14.1, Node.js, `curl`, `jq`, Make, and a POSIX environment.

```bash
make run
```

Open [http://localhost:8080](http://localhost:8080). To choose another port:

```bash
PORT=9090 make run
```

The server binds to loopback by default. Set `HOST=0.0.0.0` when running
directly in a container or when you intentionally need a non-loopback bind.

The simulation is also available as JSON from the CLI and HTTP API:

```bash
./build/allocator-fragmentation-lab --json | jq

curl 'http://localhost:8080/api/simulate?worker_processes=12&requests_per_second=240&allocations_per_request=80&small_allocation_bytes=512&large_allocation_kib=64&large_allocation_percent=5&short_lived_percent=90&long_lived_seconds=15&worker_rss_limit_mib=40&cold_start_ms=600&run_seconds=90&seed=6137'
```

On macOS 26, Zig 0.14.1 needs an explicit deployment target. The Makefile
selects macOS 15 for native builds automatically.

## Verify it

```bash
make check
make docker-check
```

`make check` rebuilds in `ReleaseSafe`, runs the seeded model and normalization
tests, verifies deterministic JSON, checks Zig formatting and browser-script
syntax, starts the server on an ephemeral port, and tests assets, input
clamping, health, API shape, bind validation, and HTTP errors.
`make docker-check` builds the image, starts its non-root runtime, and exercises
the live health and simulation endpoints through Docker’s published port.

## What the policies reveal

| Policy | Release boundary | Primary tradeoff |
| --- | --- | --- |
| Mixed-lifetime heap | Individual objects | Simple ownership, stranded holes |
| Segregated pools | Free pages within each pool | Better reuse, per-class capacity and metadata |
| Request arenas | Whole request lifetime | Low fragmentation, explicit escape handling |
| RSS-bounded recycling | Whole worker process | Hard residency bound, cold-start disruption |

Request arenas are marked as the lifetime-aligned default for this explanatory
workload, not as a universal allocator recommendation. Real software may have
values that escape request scope, shared caches, background work, DMA or pinned
memory, allocator-specific size classes, and memory mappings that arenas do not
address.

## Telemetry model

| Field | Why it matters |
| --- | --- |
| `process.rss_bytes` | Captures pages resident for the process |
| `process.rss_anon_bytes` | Separates anonymous memory from file and shared mappings |
| `heap.live_bytes` | Measures currently reachable application allocations |
| `allocator.resident_bytes` | Connects allocator pages to process residency |
| `allocator.retained_bytes` | Shows free space still held in allocator pages |
| `allocator.reclaimable_bytes` | Identifies pages a purge may return |
| `allocator.arena` | Attributes residency to a lifetime or ownership domain |
| `allocator.size_class` | Exposes mismatched reuse between allocation sizes |
| `allocation.lifetime_class` | Separates request-scoped and retained values |
| `allocation.p99_us` | Surfaces free-list search and allocator-tail cost |
| `worker.generation` | Distinguishes memory state before and after recycling |
| `worker.recycle_reason` | Connects an RSS bound to its cold-start impact |

Start by graphing live heap, allocator-resident bytes, anonymous RSS, and the
container limit together. Attribute the gap by arena, size class, route,
lifetime, worker generation, and allocation call-site. Then correlate page
reuse and bytes returned with allocation tails, purge pauses, cold starts, and
request impact.

## Kernel signals behind the lab

Linux documents `VmRSS` as the sum of anonymous, file, and shared resident
memory. `/proc/PID/smaps` gives a precise per-mapping view, while
`smaps_rollup` provides the corresponding process totals. Those signals answer
what is resident; allocator telemetry is still needed to explain why.

- [Linux kernel `/proc` filesystem documentation](https://docs.kernel.org/filesystems/proc.html)
- [Zig 0.14.1 downloads and language documentation](https://ziglang.org/download/0.14.1/)

## Model mechanics

The simulator derives a seeded allocation volume from request rate, allocations
per request, object-size mix, and lifetime mix. Long-lived bytes expire after
the configured lifetime. Freed bytes enter a modeled hole pool.

Each policy has an explicit page-reuse efficiency, page-return rate, metadata
cost, and share of holes that are immediately reclaimable. The mixed heap
reuses poorly across sizes and lifetimes. Pools improve size-compatible reuse.
Arenas return grouped request pages aggressively. Recycling removes most holes
owned by one worker after aggregate RSS crosses:

```text
worker count × worker RSS limit
```

Allocation-tail cost grows with retained holes. A recycle adds the configured
cold-start latency and impacts that worker’s share of requests.

## Model boundaries

This is an explanatory analytical simulator, not an allocator benchmark,
memory profiler, or prediction for a particular runtime. It does not allocate
the configured object volume and does not read `/proc`. RSS, retained and
reclaimable bytes, fragmentation, latency, page return, and request impact are
modeled estimates.

Real behavior depends on allocator implementation and configuration, page size,
thread caches, virtual memory mappings, kernel reclaim, transparent huge pages,
NUMA placement, allocation order, address-space history, memory pressure,
container accounting, and workload lifetimes. Validate a production hypothesis
with allocator-native statistics and kernel memory data on representative
hosts.

Built with Zig and [telemetry.sh](https://telemetry.sh) in mind. MIT licensed.
