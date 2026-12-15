;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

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

(defun shutdown-pool (pool)
  (sb-thread:with-mutex ((hclo::%pool-lock pool))
    (setf (hclo::%pool-shutdown-p pool) t)
    (sb-thread:condition-broadcast (hclo::%pool-cvar pool))))

(defun call-with-detached-pool (n fn)
  (let ((saved hclo::*async-wakeup-fd*)
        (fd (cffi:foreign-funcall "open" :string "/dev/null" :int 1 :int 0 :int))
        (pool (hclo:make-worker-pool n)))
    (setf hclo::*async-wakeup-fd* fd)
    (unwind-protect (funcall fn pool)
      (shutdown-pool pool)
      (setf hclo::*async-wakeup-fd* saved)
      (cffi:foreign-funcall "close" :int fd :int))))

(deftest worker-pool-serves-queued-jobs-in-submission-order ()
  (call-with-detached-pool
   1
   (lambda (pool)
     (let ((gate (sb-thread:make-semaphore))
           (ran (sb-thread:make-semaphore))
           (lock (sb-thread:make-mutex))
           (order '()))
       ;; the one worker is held here while jobs 0, 1, 2 queue up behind it
       (hclo::%submit-job pool -1 (lambda () (sb-thread:wait-on-semaphore gate :timeout 10)))
       (dotimes (i 3)
         (let ((i i))
           (hclo::%submit-job pool i
                              (lambda ()
                                (sb-thread:with-mutex (lock) (push i order))
                                (sb-thread:signal-semaphore ran)))))
       (sb-thread:signal-semaphore gate)
       (dotimes (i 3)
         (is (sb-thread:wait-on-semaphore ran :timeout 10)))
       (is (equal '(0 1 2) (reverse order)))))))

(deftest worker-pool-drains-and-shuts-down ()
  (let ((ran (sb-thread:make-semaphore)))
    (call-with-detached-pool
     2
     (lambda (pool)
       (dotimes (i 5)
         (hclo::%submit-job pool i (lambda () (sb-thread:signal-semaphore ran))))
       (dotimes (i 5)
         (is (sb-thread:wait-on-semaphore ran :timeout 10)))
       (shutdown-pool pool)
       (dolist (thread (hclo::%pool-threads pool))
         (is (not (eq :timed-out
                      (sb-thread:join-thread thread :timeout 10 :default :timed-out)))))))))
