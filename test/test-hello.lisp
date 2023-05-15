;;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-bsd-sockets))

(defpackage #:hclo-test
  (:use #:cl #:hu.dwim.stefil))
(in-package #:hclo-test)

(defsuite* (test-hclo :in root-suite))

(defparameter *test-port* 17891)
(defparameter *test-port-2* 17892)
(defparameter *test-port-3* 17893)
(defparameter *test-port-4* 17894)
(defparameter *test-port-5* 17895)
(defparameter *test-port-6* 17896)

(defun connect-and-send (port target)
  (let ((socket nil))
    (loop repeat 50
          do (setf socket (make-instance 'sb-bsd-sockets:inet-socket :type :stream :protocol :tcp))
             (handler-case
                 (progn
                   (sb-bsd-sockets:socket-connect socket #(127 0 0 1) port)
                   (return))
               (sb-bsd-sockets:socket-error ()
                 (sb-bsd-sockets:socket-close socket)
                 (setf socket nil)
                 (sleep 0.01)))
          finally (assert socket () "could not connect after retries"))
    (let ((stream (sb-bsd-sockets:socket-make-stream socket :input t :output t
                                                             :element-type 'character)))
      (format stream "GET ~a HTTP/1.1~c~cHost: default~c~cConnection: close~c~c~c~c"
              target #\Return #\Linefeed #\Return #\Linefeed #\Return #\Linefeed #\Return #\Linefeed)
      (force-output stream)
      stream)))

(defun read-response (stream)
  (with-output-to-string (out)
    (unwind-protect
        (loop for line = (read-line stream nil nil)
              while line
              do (write-line line out))
      (close stream))))

(defun http-get (port target)
  (read-response (connect-and-send port target)))

(defun get-and-disconnect (port target)
  (close (connect-and-send port target)))

(defun echo-handler (id)
  (lambda (req)
    (let ((query (hclo:request-query req)))
      (hclo:respond req 200 "OK"
                    :headers '(("Content-Type" . "text/plain"))
                    :body (if query
                              (format nil "id=~a~%query=~a~%" id query)
                              (format nil "id=~a~%" id))))))

(deftest dispatch-and-query-parsing ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/" (echo-handler 42))
    (hclo:register-handler host "/other" (echo-handler 99))
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port*)))

    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop")

    (let ((response (http-get *test-port* "/")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (not (search "query=" response))))

    (let ((response (http-get *test-port* "/other")))
      (is (search "200" response))
      (is (search "id=99" response)))

    (let ((response (http-get *test-port* "/?a=1&b=2")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (search "query=a=1&b=2" response)))))

(defvar *hold-pending* nil)

(defvar *cancelled-pending* nil)

(defun defer-handler (req)
  (let ((pending (hclo:defer-response req)))
    (hclo:complete-response pending 200 "OK" :body "deferred hello")))

(defun defer-hold-handler (req)
  (setf *hold-pending* (hclo:defer-response req)))

(defun trigger-handler (req)
  (when *hold-pending*
    (hclo:complete-response *hold-pending* 200 "OK" :body "deferred to A")
    (setf *hold-pending* nil))
  (hclo:respond req 200 "OK" :body "triggered"))

(defun defer-cancel-handler (req)
  (setf *cancelled-pending* (hclo:defer-response req)))

(defun complete-cancel-handler (req)
  (when *cancelled-pending*
    (hclo:complete-response *cancelled-pending* 200 "OK" :body "stale completion, should not crash"))
  (hclo:respond req 200 "OK" :body "triggered"))

(deftest deferred-response-basic-mechanism ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/defer" #'defer-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-2*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-2")

    (let ((response (http-get *test-port-2* "/defer")))
      (is (search "200" response))
      (is (search "deferred hello" response)))))

(deftest deferred-completion-reaches-waiting-client ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/defer-hold" #'defer-hold-handler)
    (hclo:register-handler host "/trigger" #'trigger-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-3*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-3")

    (let ((stream-a (connect-and-send *test-port-3* "/defer-hold")))
      (let ((response-b (http-get *test-port-3* "/trigger")))
        (is (search "200" response-b))
        (is (search "triggered" response-b)))

      (let ((response-a (read-response stream-a)))
        (is (search "200" response-a))
        (is (search "deferred to A" response-a))))))

(deftest completing-an-abandoned-pending-does-not-crash ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/defer-cancel" #'defer-cancel-handler)
    (hclo:register-handler host "/complete-cancel" #'complete-cancel-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-4*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-4")

    (get-and-disconnect *test-port-4* "/defer-cancel")
    (sleep 0.1) ; give the evloop a moment, in case anything would notice the close

    (let ((response (http-get *test-port-4* "/complete-cancel")))
      (is (search "200" response))
      (is (search "triggered" response)))))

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
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-5*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-5")

    (let ((response (http-get *test-port-5* "/async")))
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
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-6*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-6")

    (let ((streams (loop for i from 0 below 3
                          collect (connect-and-send *test-port-6* (format nil "/concurrent-~d" i)))))
      (loop for i from 0
            for stream in streams
            do (let ((response (read-response stream)))
                 (is (search "200" response))
                 (is (search (format nil "result-~d" i) response)))))))

(test-hclo)
