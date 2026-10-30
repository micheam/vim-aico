;; Fake llama-server /infill for complete_test.sh.
;; Usage: bb fake_infill.clj PORT REQUEST_LOG
;; Returns one object for n_cmpl 1 and an array for n_cmpl > 1, and appends
;; every request body to REQUEST_LOG as one JSON line.
(require '[org.httpkit.server :as s] '[cheshire.core :as json])
(def port (Integer/parseInt (first *command-line-args*)))
(def log (second *command-line-args*))
(defn cand [t] {:content t :truncated false :tokens_cached 42
                :timings {:prompt_n 3 :prompt_ms 12.5 :predicted_n 4 :predicted_ms 30.0}})
(defn handler [req]
  (let [body (json/parse-string (slurp (:body req)) true)
        n (or (:n_cmpl body) 1)]
    (spit log (str (json/generate-string body) "\n") :append true)
    {:status 200 :headers {"Content-Type" "application/json"}
     :body (json/generate-string (if (> n 1)
                                   [(cand "a + b") (cand "a - b\n\t// second line")]
                                   (cand "a + b")))}))
(s/run-server handler {:port port})
@(promise)
