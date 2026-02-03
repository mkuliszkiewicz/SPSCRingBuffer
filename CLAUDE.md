# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

SPSCRingBuffer is a **Single-Producer Single-Consumer (SPSC) lock-free ring buffer** implementation in Swift 6. It's a high-performance, thread-safe queue optimized for scenarios where exactly one thread produces data and exactly one thread consumes it, using Swift 6's native `Synchronization` framework with no external dependencies.

## Build and Test Commands

Use the Makefile for optimized builds:

```bash
# Build and run in release mode (recommended)
make

# Build only (with optimizations)
make build

# Run tests and benchmarks
make run

# Run in debug mode (interpreted, slower)
make debug

# Clean build artifacts
make clean
```

Direct Swift commands (without Makefile):

```bash
# Run in debug mode
swift Contents.swift

# Compile with optimizations
swiftc -O -whole-module-optimization Contents.swift -o spsc_ringbuffer
```

The test suite is embedded in `Contents.swift` and runs automatically when executed. Tests include:
- Basic correctness tests (push/pop, full/empty conditions)
- Concurrent correctness test (100k items, verifies order preservation)
- Throughput benchmark (1M items, measures items/second)
- Stress test (10M items, XOR checksum for data integrity)

## Core Architecture

### Lock-Free Synchronization Pattern

The implementation uses a **handshake pattern** with three memory ordering levels:

```
Producer                    Consumer
1. Write data
2. Store head (.releasing) → 3. Load head (.acquiring)
                            4. Read data
```

**Memory Ordering Usage:**
- `.relaxed` - Reading own index (only this thread writes it)
- `.acquiring` - Loading other thread's index (synchronizes with their release)
- `.releasing` - Storing own index (publishes work to other thread)

This pattern ensures that when the consumer sees an updated head, all prior producer writes are visible.

### Key Data Structures

- `buffer: UnsafeMutableBufferPointer<T?>` - Circular buffer storage
- `_head: Atomic<Int>` - Written by producer, read by consumer
- `_tail: Atomic<Int>` - Written by consumer, read by producer
- `capacity: Int` - Must be a power of 2 for efficient modulo via `& (capacity - 1)`

### Critical Methods

**`push(_ item: T) -> Bool`** (lines 59-108)
- Producer-only operation
- Returns `false` if buffer is full
- Uses `.releasing` store to publish data to consumer

**`pop() -> T?`** (lines 111-157)
- Consumer-only operation
- Returns `nil` if buffer is empty
- Uses `.releasing` store to signal slot availability to producer

**`count: Int`** (lines 159-165)
- Snapshot of current items (may be stale due to `.relaxed` ordering)
- Not synchronized - use only for monitoring, not correctness

### Design Constraints

1. **Capacity must be a power of 2** - Enforced by precondition in initializer (line 47)
2. **Single-threaded per end** - Exactly one producer and one consumer (not enforced at runtime, but required for correctness)
3. **Non-blocking** - Both `push` and `pop` return immediately; caller handles backpressure/waiting
4. **`@unchecked Sendable`** - Marked thread-safe despite unsafe pointers because memory ordering protocol guarantees safety

## Development Guidelines

When modifying this implementation:

1. **Preserve memory ordering semantics** - Each atomic operation's ordering is critical for correctness. The comments explain the reasoning; any changes must maintain the happens-before relationships.

2. **Test concurrent correctness** - The stress test (lines 243-272) uses XOR checksums to detect data races. Always verify this passes after changes.

3. **Maintain power-of-2 capacity requirement** - Index wrapping relies on bitwise AND for performance. Removing this constraint requires changing the modulo logic.

4. **Avoid adding locks** - The entire point is lock-free operation. If adding features that would require locks, consider whether they belong in a different abstraction.

5. **Memory safety with UnsafePointers** - The buffer uses `UnsafeMutableBufferPointer` for performance. Changes must maintain the invariant that each slot is written before publication and read after acquisition.

## Performance Characteristics

- Zero allocations after initialization
- Release build throughput: ~60-70M items/second (observed with Int type on Apple Silicon)
- Cache-efficient with only head/tail pointer contention between threads
- No spinning or backoff - caller must handle waiting strategies
