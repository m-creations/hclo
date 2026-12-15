;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(load "~/quicklisp/setup.lisp")
(ql:quickload :clack)
(ql:quickload :clack-handler-hunchentoot)
(in-package :cl-user)

(defparameter *body* (format nil "Hello, World!~%"))

(defparameter *app*
  (lambda (env)
    (declare (ignore env))
    (list 200 (list :content-type "text/plain") (list *body*))))

(clack:clackup *app* :server :hunchentoot :address "127.0.0.1" :port 8083)
(loop (sleep 3600))
