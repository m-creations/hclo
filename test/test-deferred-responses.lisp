;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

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
    (is (zerop (hclo:listen-on server "127.0.0.1" *deferred-response-basic-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-deferred-basic")

    (let ((response (http-get *deferred-response-basic-port* "/defer")))
      (is (search "200" response))
      (is (search "deferred hello" response)))))

(deftest deferred-completion-reaches-waiting-client ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/defer-hold" #'defer-hold-handler)
    (hclo:register-handler host "/trigger" #'trigger-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *deferred-response-cross-request-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-deferred-cross-request")

    (let ((stream-a (connect-and-send *deferred-response-cross-request-port* "/defer-hold")))
      (let ((response-b (http-get *deferred-response-cross-request-port* "/trigger")))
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
    (is (zerop (hclo:listen-on server "127.0.0.1" *deferred-response-abandoned-pending-port*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-deferred-abandoned")

    (get-and-disconnect *deferred-response-abandoned-pending-port* "/defer-cancel")
    (sleep 0.1) ; give the evloop a moment, in case anything would notice the close

    (let ((response (http-get *deferred-response-abandoned-pending-port* "/complete-cancel")))
      (is (search "200" response))
      (is (search "triggered" response)))))
