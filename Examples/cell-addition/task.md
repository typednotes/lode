# Addition cell

Deliver a standalone Lean cell that takes two natural numbers and returns their
sum as a natural number. The cell has no effects. Its JSON-RPC `call` method
accepts `[left, right]` as positional arguments and returns a JSON number.
Calling it with `[19, 23]` should return `42`.

Include a Lean proof that the implementation returns `left + right` for every
input pair. Deliver a warning-free executable worker and report the published
Git commit.
