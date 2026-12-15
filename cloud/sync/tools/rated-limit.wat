;; The isolated K kernel tests only scalar WebAssembly overhead. The campaign port is JavaScript.
(module
  (func (export "rated_limit") (param $rolling f64) (result i32)
    (local $ratio f64) (local $value f64) (local $round f64)
    (local.set $ratio (f64.max (f64.const 0) (f64.min (f64.const 1)
      (f64.div (local.get $rolling) (f64.const 0.90)))))
    (local.set $value (f64.add (f64.const 5)
      (f64.mul (f64.mul (f64.const 155) (local.get $ratio)) (local.get $ratio))))
    (local.set $round (f64.floor (f64.add (local.get $value) (f64.const 0.5))))
    (i32.trunc_f64_s (select (local.get $round) (f64.floor (local.get $value))
      (f64.le (f64.abs (f64.sub (local.get $value) (local.get $round))) (f64.const 0.000000001)))))
)
