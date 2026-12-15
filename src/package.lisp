;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(uiop:define-package #:hclo-ffi (:use))
(uiop:define-package #:hclo-ffi.accessors (:use))
(uiop:define-package #:hclo-ffi.functions (:use))

(uiop:define-package #:hclo
  (:use #:cl
        #:autowrap.minimal
        #:hclo-ffi.accessors
        #:hclo-ffi.functions)
  (:export #:make-server
           #:add-host
           #:register-handler
           #:listen-on
           #:make-tls-context
           #:listen-on-tls
           #:listen-on-quic
           #:run
           #:respond
           #:defer-response
           #:complete-response
           #:start-stream
           #:stream-send
           #:stream-close
           #:request-method
           #:request-path
           #:request-query
           #:request-body
           #:request-body-octets
           #:request-header
           #:create-wakeup
           #:make-worker-pool
           #:start-async-worker-pool
           #:defer-async
           ;; outbound requests
           #:http-request
           #:http-error
           #:http-error-status
           #:http-error-url))
