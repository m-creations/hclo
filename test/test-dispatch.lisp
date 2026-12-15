;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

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

(deftest request-header-access ()
  (let* ((server (hclo:make-server))
         (port 17905)
         (host (hclo:add-host server "default" port)))
    (hclo:register-handler
     host "/hdr"
     (lambda (req)
       (hclo:respond req 200 "OK"
                     :body (format nil "im=~a|pf=~a|absent=~a"
                                   (hclo:request-header req "If-Match")
                                   (hclo:request-header req "PREFER")
                                   (hclo:request-header req "X-Nope")))))
    (is (zerop (hclo:listen-on server "127.0.0.1" port)))
    (sb-thread:make-thread (lambda () (hclo:run server))
                           :name "hclo-evloop-headers")
    (let ((response
            (with-output-to-string (s)
              (uiop:run-program
               (list "curl" "-s" "-m" "5"
                     "-H" "If-Match: W/\"3\""
                     "-H" "Prefer: handling=lenient"
                     (format nil "http://127.0.0.1:~d/hdr" port))
               :output s))))
      (is (search "im=W/\"3\"" response))
      (is (search "pf=handling=lenient" response))
      (is (search "absent=NIL" response)))))
