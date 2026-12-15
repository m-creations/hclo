;;; SPDX-FileCopyrightText: © 2024 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(defun stream-all-handler (req)
  ;; no assertions here: the handler runs on the event-loop thread
  (let ((stream (hclo:start-stream
                 req :headers '(("content-type" . "text/event-stream")))))
    (hclo:stream-send stream "data: one")
    (hclo:stream-send stream (format nil "~c~c" #\Linefeed #\Linefeed))
    (hclo:stream-send stream "data: two")
    (hclo:stream-close stream)))

(defvar *held-stream* nil)

(defvar *held-stream-closed* nil)

(defun stream-hold-handler (req)
  (setf *held-stream*
        (hclo:start-stream req
                           :headers '(("content-type" . "text/event-stream"))
                           :on-close (lambda () (setf *held-stream-closed* t))))
  (hclo:stream-send *held-stream* "hello "))

(defun stream-push-handler (req)
  (when *held-stream*
    (hclo:stream-send *held-stream* "world")
    (hclo:stream-close *held-stream*))
  (hclo:respond req 200 "OK" :body "pushed"))

(defun stream-push-only-handler (req)
  (let ((accepted (and *held-stream*
                       (hclo:stream-send *held-stream* "into the void"))))
    (hclo:respond req 200 "OK"
                  :body (format nil "accepted=~a closed=~a"
                                accepted *held-stream-closed*))))

(deftest streaming-basic-chunks-arrive-in-order ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/stream-all" #'stream-all-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *streaming-basic-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-streaming-basic")

    (let ((response (http-get *streaming-basic-port* "/stream-all")))
      (is (search "200" response))
      (is (search "text/event-stream" response))
      (is (search "data: one" response))
      (is (< (search "data: one" response) (search "data: two" response))))))

(deftest streaming-pushed-chunk-reaches-held-stream ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/stream-hold" #'stream-hold-handler)
    (hclo:register-handler host "/stream-push" #'stream-push-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *streaming-cross-request-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-streaming-cross")

    (setf *held-stream* nil *held-stream-closed* nil)
    (let ((stream-a (connect-and-send *streaming-cross-request-port* "/stream-hold")))
      (sleep 0.1) ; let the hold handler run before pushing
      (let ((response-b (http-get *streaming-cross-request-port* "/stream-push")))
        (is (search "pushed" response-b)))
      (let ((response-a (read-response stream-a)))
        (is (search "200" response-a))
        (is (search "hello " response-a))
        (is (search "world" response-a))))))

(deftest streaming-on-close-fires-and-late-sends-are-refused ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/stream-hold" #'stream-hold-handler)
    (hclo:register-handler host "/stream-push-only" #'stream-push-only-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *streaming-close-callback-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-streaming-close")

    (setf *held-stream* nil *held-stream-closed* nil)
    (get-and-disconnect *streaming-close-callback-port* "/stream-hold")
    (sleep 0.1)

    ;; after the first push into the dead socket the Lisp side refuses the send
    (http-get *streaming-close-callback-port* "/stream-push-only")
    (sleep 0.1)
    (let ((response (http-get *streaming-close-callback-port* "/stream-push-only")))
      (is (search "accepted=NIL" response))
      (is (search "closed=T" response)))
    (is (eq t *held-stream-closed*))))
