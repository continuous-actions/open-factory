A new `.unwrap()` on user-controlled input in a non-test code path: a malformed config panics the service. The project forbids production panics.
