;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-bsd-sockets))

(defpackage #:hclo-test
  (:use #:cl #:hu.dwim.stefil))
(in-package #:hclo-test)

(defsuite* (test-hclo :in root-suite))

(defparameter *http-client-port* 17910)
(defparameter *dispatch-port* 17890)
(defparameter *deferred-response-basic-port* 17891)
(defparameter *deferred-response-cross-request-port* 17892)
(defparameter *deferred-response-abandoned-pending-port* 17893)
(defparameter *async-worker-pool-round-trip-port* 17894)
(defparameter *async-worker-pool-concurrent-port* 17895)
(defparameter *tls-listener-plain-port* 17896)
(defparameter *tls-listener-tls-port* 17897)
(defparameter *tls-listener-http2-port* 17902)
(defparameter *tls-min-version-port* 17898)
(defparameter *tls-cipher-suite-port* 17899)
(defparameter *tls-max-version-port* 17900)
(defparameter *tls-client-ca-file-port* 17901)
(defparameter *quic-listener-plain-port* 17903)
(defparameter *quic-listener-quic-port* 17904)
;; not adjacent to *http-client-port*: that suite expects the next port free
(defparameter *streaming-basic-port* 17920)
(defparameter *streaming-cross-request-port* 17921)
(defparameter *streaming-close-callback-port* 17922)

(defun run-curl (args)
  (multiple-value-bind (output error-output exit-code)
      (uiop:run-program (cons "curl" args) :output :string :error-output :output :ignore-error-status t)
    (declare (ignore error-output))
    (values output exit-code)))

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
