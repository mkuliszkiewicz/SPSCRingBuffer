import Foundation
import Synchronization

/// Single-Producer Single-Consumer lock-free ring buffer
/// Uses Swift 6 native atomics - no external dependencies
///
/// Memory Ordering Primer:
/// =======================
/// CPUs and compilers reorder instructions for performance. In single-threaded
/// code this is invisible, but with multiple threads, reordering can cause
/// one thread to see another thread's writes in the wrong order.
///
/// Three ordering levels used here:
///
/// • .relaxed  - No ordering guarantees. Just atomic read/write.
///               Use when you're the only thread writing to this variable.
///
/// • .acquiring - "Barrier after load": prevents reads/writes AFTER this load
///                from being reordered BEFORE it. Pairs with .releasing.
///                Use when loading a value that another thread released.
///
/// • .releasing - "Barrier before store": ensures all writes BEFORE this store
///                are visible to other threads BEFORE they see this store.
///                Use when publishing data for another thread to consume.
///
/// The Handshake Pattern:
/// ----------------------
///   Producer                         Consumer
///   ────────                         ────────
///   1. Write data to buffer
///   2. Store head (.releasing)  ───► 3. Load head (.acquiring)
///                                    4. Read data from buffer
///
/// The release/acquire pair creates a "synchronizes-with" relationship:
/// Everything before the release is visible after the acquire.
///
final class SPSCRingBuffer<T>: @unchecked Sendable {
    private let buffer: UnsafeMutableBufferPointer<T?>
    private let capacity: Int
    
    // _head: Producer writes, Consumer reads
    // _tail: Consumer writes, Producer reads
    private let _head = Atomic<Int>(0)
    private let _tail = Atomic<Int>(0)
    
    init(capacity: Int) {
        precondition(capacity > 0 && (capacity & (capacity - 1)) == 0,
                     "Capacity must be a power of 2")
        self.capacity = capacity
        self.buffer = .allocate(capacity: capacity)
        buffer.initialize(repeating: nil)
    }
    
    deinit {
        buffer.deallocate()
    }
    
    /// Producer: push item into buffer
    func push(_ item: T) -> Bool {
        // ┌─────────────────────────────────────────────────────────────────┐
        // │ LOAD OUR OWN INDEX: .relaxed                                    │
        // │                                                                 │
        // │ We (producer) are the ONLY thread that writes to _head.         │
        // │ No other thread can change it between our load and store.       │
        // │ Therefore, no synchronization needed - just read the value.     │
        // └─────────────────────────────────────────────────────────────────┘
        let currentHead = _head.load(ordering: .relaxed)
        
        // ┌─────────────────────────────────────────────────────────────────┐
        // │ LOAD OTHER THREAD'S INDEX: .acquiring                           │
        // │                                                                 │
        // │ Consumer writes to _tail with .releasing when it frees a slot.  │
        // │ We need .acquiring to "synchronize-with" that release.          │
        // │                                                                 │
        // │ This ensures: if we see tail moved forward, the slot is truly   │
        // │ free - the consumer has finished reading from it.               │
        // │                                                                 │
        // │ Without .acquiring: we might see the new tail value but the     │
        // │ consumer's read might not be complete yet (reordering!).        │
        // └─────────────────────────────────────────────────────────────────┘
        let currentTail = _tail.load(ordering: .acquiring)
        
        let nextHead = (currentHead + 1) & (capacity - 1)
        if nextHead == currentTail {
            return false // Full
        }
        
        // Write data into the buffer slot
        // This is a normal (non-atomic) write - safe because only producer
        // writes here, and consumer won't read until we update _head
        buffer[currentHead] = item
        
        // ┌─────────────────────────────────────────────────────────────────┐
        // │ STORE OUR INDEX: .releasing                                     │
        // │                                                                 │
        // │ This is the critical publish point. The .releasing ordering     │
        // │ guarantees that the buffer write above is visible to any        │
        // │ thread that loads this _head value with .acquiring.             │
        // │                                                                 │
        // │ Think of it as: "flush all my writes, THEN update the index"    │
        // │                                                                 │
        // │ Without .releasing: consumer might see the new head but read    │
        // │ stale/garbage data because our buffer write was reordered       │
        // │ to happen AFTER the head update.                                │
        // └─────────────────────────────────────────────────────────────────┘
        _head.store(nextHead, ordering: .releasing)
        return true
    }
    
    /// Consumer: pop item from buffer
    func pop() -> T? {
        // ┌─────────────────────────────────────────────────────────────────┐
        // │ LOAD OUR OWN INDEX: .relaxed                                    │
        // │                                                                 │
        // │ Same reasoning as producer: we (consumer) are the ONLY thread   │
        // │ that writes to _tail. No synchronization needed.                │
        // └─────────────────────────────────────────────────────────────────┘
        let currentTail = _tail.load(ordering: .relaxed)
        
        // ┌─────────────────────────────────────────────────────────────────┐
        // │ LOAD OTHER THREAD'S INDEX: .acquiring                           │
        // │                                                                 │
        // │ Producer writes to _head with .releasing when it adds data.     │
        // │ We need .acquiring to "synchronize-with" that release.          │
        // │                                                                 │
        // │ This ensures: if we see head moved forward, the data is truly   │
        // │ there - the producer has finished writing to the slot.          │
        // │                                                                 │
        // │ Without .acquiring: we might see new head value but read        │
        // │ uninitialized/partial data (CPU reordered producer's writes).   │
        // └─────────────────────────────────────────────────────────────────┘
        let currentHead = _head.load(ordering: .acquiring)
        
        if currentTail == currentHead {
            return nil // Empty
        }
        
        // Read data from buffer slot
        // Safe because producer won't overwrite until we update _tail
        let item = buffer[currentTail]
        buffer[currentTail] = nil
        
        let nextTail = (currentTail + 1) & (capacity - 1)
        
        // ┌─────────────────────────────────────────────────────────────────┐
        // │ STORE OUR INDEX: .releasing                                     │
        // │                                                                 │
        // │ Signals to producer that this slot is now free.                 │
        // │ The .releasing ensures our read (and nil write) above           │
        // │ completes before producer sees the updated tail.                │
        // │                                                                 │
        // │ Without .releasing: producer might see the new tail and         │
        // │ overwrite the slot while we're still reading from it.           │
        // └─────────────────────────────────────────────────────────────────┘
        _tail.store(nextTail, ordering: .releasing)
        return item
    }
    
    var count: Int {
        // Both relaxed: just a snapshot, no synchronization guarantees
        // Value may be stale immediately after reading
        let h = _head.load(ordering: .relaxed)
        let t = _tail.load(ordering: .relaxed)
        return (h - t + capacity) & (capacity - 1)
    }
}

// MARK: - Tests

func runTests() {
    print("Lock-Free SPSC Ring Buffer (Swift 6 Native)\n")
    
    // Basic test
    print("Test: Basic Push/Pop")
    let buffer = SPSCRingBuffer<Int>(capacity: 4)
    assert(buffer.push(1))
    assert(buffer.push(2))
    assert(buffer.push(3))
    assert(!buffer.push(4)) // Full
    assert(buffer.pop() == 1)
    assert(buffer.pop() == 2)
    assert(buffer.pop() == 3)
    assert(buffer.pop() == nil) // Empty
    print("✓ Passed\n")
    
    // Concurrent test
    print("Test: Concurrent (100k items)")
    let concurrent = SPSCRingBuffer<Int>(capacity: 1024)
    let itemCount = 100_000
    var results: [Int] = []
    results.reserveCapacity(itemCount)
    
    let done = DispatchSemaphore(value: 0)
    
    // Consumer
    DispatchQueue.global().async {
        var count = 0
        while count < itemCount {
            if let item = concurrent.pop() {
                results.append(item)
                count += 1
            }
        }
        done.signal()
    }
    
    // Producer
    for i in 0..<itemCount {
        while !concurrent.push(i) {}
    }
    
    done.wait()
    
    // Verify order
    for (i, v) in results.enumerated() {
        assert(v == i, "Mismatch at \(i)")
    }
    print("✓ Passed\n")
    
    // Throughput
    print("Test: Throughput (1M items)")
    let fast = SPSCRingBuffer<Int>(capacity: 8192)
    let total = 1_000_000
    var consumed = 0
    let sem = DispatchSemaphore(value: 0)
    
    DispatchQueue.global().async {
        while consumed < total {
            if fast.pop() != nil { consumed += 1 }
        }
        sem.signal()
    }
    
    let start = CFAbsoluteTimeGetCurrent()
    for i in 0..<total {
        while !fast.push(i) {}
    }
    sem.wait()
    let elapsed = CFAbsoluteTimeGetCurrent() - start
    
    print("✓ \(String(format: "%.0f", Double(total)/elapsed)) items/sec\n")
    
    // 10 Million stress test
    print("Test: Stress Test (10M items)")
    let stress = SPSCRingBuffer<Int>(capacity: 16384)
    let stressTotal = 10_000_000
    var stressConsumed = 0
    var checksum: Int = 0
    let stressSem = DispatchSemaphore(value: 0)
    
    DispatchQueue.global().async {
        while stressConsumed < stressTotal {
            if let val = stress.pop() {
                checksum ^= val  // XOR checksum to verify data integrity
                stressConsumed += 1
            }
        }
        stressSem.signal()
    }
    
    let stressStart = CFAbsoluteTimeGetCurrent()
    var expectedChecksum: Int = 0
    for i in 0..<stressTotal {
        expectedChecksum ^= i
        while !stress.push(i) {}
    }
    stressSem.wait()
    let stressElapsed = CFAbsoluteTimeGetCurrent() - stressStart
    
    assert(checksum == expectedChecksum, "Data corruption detected!")
    print("✓ \(String(format: "%.0f", Double(stressTotal)/stressElapsed)) items/sec")
    print("  Checksum verified: \(checksum == expectedChecksum)\n")
    
    print("All tests passed! ✓")
}

runTests()
