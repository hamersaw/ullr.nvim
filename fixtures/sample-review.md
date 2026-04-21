# Ullr Review: review

**Scope:** 3 files analyzed | **Agents:** bugs (opus), perf (sonnet), tests (haiku), compliance (haiku)

---

## Critical
- [bugs] **InterruptedException swallowed without restoring interrupt flag** — lance-spark-base_2.12/src/main/java/org/lance/spark/write/ArrowBatchWriteBuffer.java:86
  `fragmentCreationTask.get()` can throw `InterruptedException` which is caught upstream without calling `Thread.currentThread().interrupt()`, silently losing the interrupt state and risking deadlocks in downstream waiters.
  **Fix:** On catching InterruptedException, call `Thread.currentThread().interrupt()` before wrapping or rethrowing.

## High
- [bugs] **Overly broad exception catch around close()** — lance-spark-base_2.12/src/main/java/org/lance/spark/read/LanceColumnarPartitionReader.java:72-74
  The entire `catch` arm wraps every throwable from `fragmentReader.close()` into an IOException, masking programming errors like NPEs that should surface loudly during test runs. The re-throw on line 73 further erases the original stack trace location.
  **Fix:** Narrow to the specific checked exceptions `close()` declares, and let RuntimeExceptions propagate untouched.
- [tests] **Zero coverage for 5-null constructor call** — lance-spark-3.4_2.12/src/main/java/org/lance/spark/LanceSparkDataSource.java:21
  `new LanceDataset(readOptions, sparkSchema, null, null, null, false, null)` is the sole construction site in the 3.4 shim and has no corresponding unit test exercising the null-arg paths.
  **Fix:** Add a test in `lance-spark-3.4_2.12/src/test` that constructs the dataset and asserts expected behavior for each null-arg branch.

---

## Summary
One critical concurrency bug in `ArrowBatchWriteBuffer` needs addressing before merge — the dropped interrupt flag can deadlock in practice. Two high-severity issues around exception granularity and test coverage round out the review.
