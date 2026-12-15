;;; SPDX-FileCopyrightText: © 2024 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(deftest http-client-round-trip ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler
     host "/echo"
     (lambda (req)
       (let ((method (hclo:request-method req))
             (seen (hclo:request-header req "X-Probe")))
         (hclo:respond req 200 "OK"
                       :headers '(("Content-Type" . "text/plain"))
                       :body (format nil "method=~a probe=~a body=~a"
                                     method (or seen "-")
                                     (or (hclo:request-body req) "-"))))))
    (hclo:register-handler
     host "/teapot"
     (lambda (req) (hclo:respond req 418 "I'm a teapot" :body "short and stout")))
    (hclo:register-handler
     host "/empty"
     (lambda (req) (hclo:respond req 204 "No Content" :body "")))
    (hclo:register-handler
     host "/big"
     (lambda (req)
       (hclo:respond req 200 "OK"
                     :body (make-string 200000 :initial-element #\x))))
    (hclo:register-handler
     host "/hang"
     (lambda (req) (hclo:defer-response req)))
    (is (zerop (hclo:listen-on server "127.0.0.1" *http-client-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server))
                           :name "hclo-evloop-http-client")

    (flet ((url (path) (format nil "http://127.0.0.1:~d~a"
                               *http-client-port* path)))
      ;; wait until the listener accepts
      (loop repeat 50
            until (ignore-errors (hclo:http-request (url "/echo")) t)
            do (sleep 0.1))
      ;; A plain GET, with a request header the handler echoes back.
      (multiple-value-bind (status body)
          (hclo:http-request (url "/echo")
                             :headers '(("X-Probe" . "seen")))
        (is (= 200 status))
        (let ((text (sb-ext:octets-to-string body :external-format :utf-8)))
          (is (search "method=GET" text))
          (is (search "probe=seen" text))))

      ;; A POST carries its body.
      (multiple-value-bind (status body)
          (hclo:http-request (url "/echo") :method "POST" :body "a=1&b=2")
        (is (= 200 status))
        (let ((text (sb-ext:octets-to-string body :external-format :utf-8)))
          (is (search "method=POST" text))
          (is (search "body=a=1&b=2" text))))

      ;; an unwanted status is an answer, not an error
      (multiple-value-bind (status body)
          (hclo:http-request (url "/teapot"))
        (is (= 418 status))
        (is (string= "short and stout"
                     (sb-ext:octets-to-string body :external-format :utf-8))))

      ;; A response with no body at all completes rather than hanging.
      (multiple-value-bind (status body) (hclo:http-request (url "/empty"))
        (is (= 204 status))
        (is (zerop (length body))))

      ;; larger than the initial buffer: the Lisp side grows to it
      (multiple-value-bind (status body) (hclo:http-request (url "/big"))
        (is (= 200 status))
        (is (= 200000 (length body))))

      ;; a body over the caller's limit is refused
      (signals hclo:http-error (hclo:http-request (url "/big") :limit 1024))

      ;; nothing listening: a condition
      (signals hclo:http-error
        (hclo:http-request (format nil "http://127.0.0.1:~d/"
                                   (+ *http-client-port* 1))))

      ;; Not a URL at all.
      (signals hclo:http-error (hclo:http-request "not-a-url"))

      ;; the calls after a timed-out request get their own answers
      (loop repeat 20
            do (signals hclo:http-error
                 (hclo:http-request (url "/hang") :timeout 50))
               (multiple-value-bind (status body)
                   (hclo:http-request (url "/teapot"))
                 (is (= 418 status))
                 (is (string= "short and stout"
                              (sb-ext:octets-to-string
                               body :external-format :utf-8))))
               (is (= 204 (hclo:http-request (url "/empty"))))))))
