;;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(deftest dispatch-and-query-parsing ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/" (echo-handler 42))
    (hclo:register-handler host "/other" (echo-handler 99))
    (is (zerop (hclo:listen-on server "127.0.0.1" *dispatch-port*)))

    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-dispatch")

    (let ((response (http-get *dispatch-port* "/")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (not (search "query=" response))))

    (let ((response (http-get *dispatch-port* "/other")))
      (is (search "200" response))
      (is (search "id=99" response)))

    (let ((response (http-get *dispatch-port* "/?a=1&b=2")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (search "query=a=1&b=2" response)))))
