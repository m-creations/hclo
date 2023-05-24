;;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(defun async-handler (pool)
  (lambda (req)
    (hclo:defer-async
     pool req
     (lambda ()
       (sleep 0.05) ; stand-in for a slow query -- runs on a worker thread
       "async result")
     (lambda (pending result)
       (destructuring-bind (status . value) result
         (if (eq status :ok)
             (hclo:complete-response pending 200 "OK" :body value)
             (hclo:complete-response pending 500 "Internal Server Error" :body value)))))))

(deftest worker-pool-async-round-trip ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (pool (hclo:start-async-worker-pool server 2)))
    (hclo:register-handler host "/async" (async-handler pool))
    (is (zerop (hclo:listen-on server "127.0.0.1" *async-worker-pool-round-trip-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-async-round-trip")

    (let ((response (http-get *async-worker-pool-round-trip-port* "/async")))
      (is (search "200" response))
      (is (search "async result" response)))))

(deftest worker-pool-routes-concurrent-requests-correctly ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (pool (hclo:start-async-worker-pool server 4)))
    (dotimes (i 3)
      (let ((i i)) ; a fresh binding per iteration
        (hclo:register-handler
         host (format nil "/concurrent-~d" i)
         (lambda (req)
           (hclo:defer-async
            pool req
            (lambda () (sleep (* 0.01 (1+ i))) (format nil "result-~d" i))
            (lambda (pending result)
              (hclo:complete-response pending 200 "OK" :body (cdr result))))))))
    (is (zerop (hclo:listen-on server "127.0.0.1" *async-worker-pool-concurrent-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-async-concurrent")

    (let ((streams (loop for i from 0 below 3
                          collect (connect-and-send *async-worker-pool-concurrent-port* (format nil "/concurrent-~d" i)))))
      (loop for i from 0
            for stream in streams
            do (let ((response (read-response stream)))
                 (is (search "200" response))
                 (is (search (format nil "result-~d" i) response)))))))
