(ns mandy.strategy
  (:require [cheshire.core :as json]
            [clj-yaml.core :as yaml]
            [clojure.java.io :as io]
            [clojure.java.shell :refer [sh]]
            [clojure.string :as str])
  (:import [java.io File]))

(defonce ^:private strategy-cache (atom nil))

(defonce ^:private version-cache (atom nil))

(defn app-version
  "Return the unified Mandy SemVer string from embedded VERSION resource or repo VERSION file."
  []
  (or @version-cache
      (let [from-res (when-let [r (io/resource "VERSION")]
                       (try (str/trim (slurp r)) (catch Exception _ nil)))
            from-disk (some (fn [^File f]
                              (when (and f (.exists f) (.isFile f))
                                (try (str/trim (slurp f)) (catch Exception _ nil))))
                            [(some-> (System/getenv "MANDY_ROOT") (io/file "VERSION"))
                             (io/file (System/getProperty "user.dir") "VERSION")])
            v (first (remove str/blank? [from-res from-disk "0.5.0"]))]
        (reset! version-cache v)
        v)))

(def ^:private default-strategy
  {:man_sections [1 6 8]
   :max_candidates 5
   :exact_binary_limit 1
   :default_limit 2
   :max_flags_per_tool 5
   :max_flag_desc_chars 75
   :lean_max_flags_per_tool 3
   :lean_max_flag_desc_chars 48
   :lean_unmatched_flag_cap 1
   :l1_cache_ttl_ms 30000
   :preflight_specialized_tools ["b2sum" "tree" "pdftotext" "pdfunite" "ys" "busybox"]
   :min_candidate_score 40
   :help_timeout_ms 1500
   :man_deep_timeout_ms 2500
   :cache_rel_path ".cache/mandy/discovery-cache.json"
   :path_priority ["/usr/bin" "/bin" "/usr/sbin" "/sbin" "/usr/local/bin"]
   :stopwords ["the" "a" "an" "to" "for" "of" "in" "on" "with" "using" "file" "files"
               "command" "tool" "cli" "ubuntu" "alpine" "debian" "fedora" "arch" "macos"
               "posix" "linux" "how" "and" "or" "from" "into" "all" "get" "list" "show"
               "run" "make" "use" "check" "find" "create" "convert" "extract"]
   :intent_synonyms {}
   :blocked_package_managers ["apt" "apt-get" "dpkg" "snap" "apk" "dnf" "yum" "pacman" "zypper" "brew" "pip" "pip3" "npm" "cargo"]
   :command_safety {}
   :weights {:exact_binary_match 120
             :binary_prefix_match 60
             :package_name_match 50
             :apropos_match 40
             :dpkg_description_match 30
             :man_deep_match 25
             :intent_token_in_summary 15
             :intent_token_in_flags 12
             :has_man_page 10
             :dpkg_managed 8
             :standard_usr_bin 5}})

(defn- find-strategy-file
  "Find plugins/posix_discovery.ys (or legacy ubuntu_discovery.ys) across MANDY_ROOT, cwd, or jar parent dir."
  []
  (let [cp (System/getProperty "java.class.path")
        first-cp (when-not (str/blank? cp)
                   (first (str/split cp (re-pattern (System/getProperty "path.separator")))))
        ^File jar-parent (when-not (str/blank? first-cp)
                           (.getParentFile (.getAbsoluteFile (io/file first-cp))))
        names ["posix_discovery.ys" "ubuntu_discovery.ys"]
        candidates (for [fname names
                         base [(System/getenv "MANDY_ROOT")
                               "."
                               (when jar-parent (.getAbsolutePath jar-parent))
                               (when-let [^File gp (some-> jar-parent .getParentFile)]
                                 (.getAbsolutePath gp))]
                         :when base]
                     (io/file base "plugins" fname))]
    (first (filter #(and % (.exists ^File %) (.isFile ^File %)) candidates))))

(defn- strip-ys-header [content]
  (let [lines (str/split-lines content)]
    (if (and (seq lines) (str/starts-with? (str/trim (first lines)) "!yamlscript"))
      (str/join "\n" (rest lines))
      content)))

(defn- eval-ys-text
  "Evaluate YAMLScript text. Fast-path !yamlscript/v0/data via in-process clj-yaml, reserving `ys -J` for code mode."
  [^File file ^String content]
  (let [trimmed (str/trim (or content ""))
        data-mode? (str/starts-with? trimmed "!yamlscript/v0/data")]
    (if data-mode?
      (try
        (yaml/parse-string (strip-ys-header content) true)
        (catch Exception _
          (let [res (when file
                      (try
                        (sh "ys" "-J" (.getAbsolutePath file))
                        (catch Exception _ nil)))]
            (when (and res (zero? (:exit res)) (not (str/blank? (:out res))))
              (json/parse-string (:out res) true)))))
      (let [res (when file
                  (try
                    (sh "ys" "-J" (.getAbsolutePath file))
                    (catch Exception _ nil)))]
        (if (and res (zero? (:exit res)) (not (str/blank? (:out res))))
          (json/parse-string (:out res) true)
          (yaml/parse-string (strip-ys-header content) true))))))

(defn load-strategy
  "Load POSIX discovery strategy from plugins/posix_discovery.ys (with ubuntu_discovery.ys fallback), memoized by mtime."
  []
  (let [^File file (find-strategy-file)]
    (if file
      (let [mtime (.lastModified file)
            cached @strategy-cache]
        (if (and cached (= (:mtime cached) mtime) (= (:path cached) (.getAbsolutePath file)))
          (:data cached)
          (let [raw (slurp file)
                parsed (merge default-strategy (eval-ys-text file raw))]
            (reset! strategy-cache {:mtime mtime
                                    :path (.getAbsolutePath file)
                                    :data parsed})
            parsed)))
      (if-let [res (or (io/resource "posix_discovery.ys")
                       (io/resource "ubuntu_discovery.ys"))]
        (let [cached @strategy-cache]
          (if (and cached (= (:path cached) :resource))
            (:data cached)
            (let [raw (slurp res)
                  parsed (merge default-strategy (eval-ys-text nil raw))]
              (reset! strategy-cache {:mtime 0 :path :resource :data parsed})
              parsed)))
        default-strategy))))

(def load-ubuntu-strategy load-strategy)
