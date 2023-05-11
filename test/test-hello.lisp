;;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-bsd-sockets))

(defpackage #:hclo-test
  (:use #:cl #:hu.dwim.stefil))
(in-package #:hclo-test)

(defsuite* (test-hclo :in root-suite))

(defparameter *test-port* 17891)

(defun echo-handler (id)
  (lambda (req)
    (let ((query (hclo:request-query req)))
      (hclo:respond req 200 "OK"
                    :headers '(("Content-Type" . "text/plain"))
                    :body (if query
                              (format nil "id=~a~%query=~a~%" id query)
                              (format nil "id=~a~%" id))))))

(defun http-get (target)
  (let ((socket nil))
    (loop repeat 50
          do (setf socket (make-instance 'sb-bsd-sockets:inet-socket :type :stream :protocol :tcp))
             (handler-case
                 (progn
                   (sb-bsd-sockets:socket-connect socket #(127 0 0 1) *test-port*)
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
      (with-output-to-string (out)
        (loop for line = (read-line stream nil nil)
              while line
              do (write-line line out))))))

(deftest dispatch-and-query-parsing ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/" (echo-handler 42))
    (hclo:register-handler host "/other" (echo-handler 99))
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port*)))

    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop")

    (let ((response (http-get "/")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (not (search "query=" response))))

    (let ((response (http-get "/other")))
      (is (search "200" response))
      (is (search "id=99" response)))

    (let ((response (http-get "/?a=1&b=2")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (search "query=a=1&b=2" response)))))

(test-hclo)
