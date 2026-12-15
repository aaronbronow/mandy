(ns mandy.pkg
  (:require [clojure.java.io :as io]
            [clojure.string :as str])
  (:import [java.io File]
           [java.util.concurrent TimeUnit]))

(defonce ^:private pkg-db-cache (atom nil))

(defn- run-proc
  "Run process with closed stdin and timeout, returning {:exit :out}."
  [cmd-vec timeout-ms]
  (try
    (let [pb (ProcessBuilder. ^java.util.List (mapv str cmd-vec))
          _ (.redirectErrorStream pb false)
          proc (.start pb)]
      (.close (.getOutputStream proc))
      (let [out-fut (future (slurp (.getInputStream proc) :encoding "UTF-8"))
            err-fut (future (slurp (.getErrorStream proc) :encoding "UTF-8"))
            finished? (.waitFor proc (long timeout-ms) TimeUnit/MILLISECONDS)]
        (if finished?
          (let [out @out-fut]
            @err-fut
            {:exit (.exitValue proc) :out out})
          (do (.destroyForcibly proc)
              (future-cancel out-fut)
              (future-cancel err-fut)
              {:exit 124 :out ""}))))
    (catch Exception _
      {:exit 127 :out ""})))

(defn- which-bin? [bin]
  (some (fn [dir]
          (let [^File f (io/file dir bin)]
            (and (.exists f) (.isFile f) (.canExecute f))))
        (str/split (or (System/getenv "PATH") "") (re-pattern File/pathSeparator))))

(defn- dpkg-status-path []
  (or (not-empty (System/getenv "MANDY_DPKG_STATUS"))
      "/var/lib/dpkg/status"))

(defn- apk-installed-path []
  (or (not-empty (System/getenv "MANDY_APK_INSTALLED"))
      "/lib/apk/db/installed"))

(defn- pacman-local-path []
  (or (not-empty (System/getenv "MANDY_PACMAN_LOCAL"))
      "/var/lib/pacman/local"))

(defn detect-pm
  "Detect active Linux/POSIX package manager (:dpkg, :apk, :pacman, :rpm, or :path)."
  []
  (if-let [override (some-> (System/getenv "MANDY_PM") str/trim str/lower-case not-empty)]
    (case override
      "dpkg" :dpkg
      "apk" :apk
      "pacman" :pacman
      "rpm" :rpm
      "path" :path
      :path)
    (cond
      (.isFile (io/file (dpkg-status-path))) :dpkg
      (.isFile (io/file (apk-installed-path))) :apk
      (.isDirectory (io/file (pacman-local-path))) :pacman
      (or (.isDirectory (io/file "/var/lib/rpm")) (which-bin? "rpm")) :rpm
      :else :path)))

(defn pkg-db-mtime
  "Return mtime of the active package manager database (or -1 if unavailable)."
  []
  (case (detect-pm)
    :dpkg (let [^File f (io/file (dpkg-status-path))]
            (if (.exists f) (.lastModified f) -1))
    :apk (let [^File f (io/file (apk-installed-path))]
           (if (.exists f) (.lastModified f) -1))
    :pacman (let [^File d (io/file (pacman-local-path))]
              (if (.isDirectory d) (.lastModified d) -1))
    -1))

(defn parse-dpkg-status-text
  "Parse /var/lib/dpkg/status stanzas into {pkg {:version ... :summary ... :search-text ...}}."
  [^String text]
  (let [stanzas (str/split (or text "") #"\r?\n\r?\n+")]
    (reduce (fn [acc stanza]
              (let [lines (str/split-lines stanza)
                    parsed (reduce (fn [m line]
                                     (cond
                                       (str/starts-with? line "Package: ")
                                       (assoc m :pkg (str/trim (subs line 9)))

                                       (str/starts-with? line "Status: ")
                                       (assoc m :status (str/trim (subs line 8)))

                                       (str/starts-with? line "Version: ")
                                       (assoc m :version (str/trim (subs line 9)))

                                       (str/starts-with? line "Description: ")
                                       (assoc m :summary (str/trim (subs line 13))
                                              :in-desc true)

                                       (and (:in-desc m) (str/starts-with? line " "))
                                       (update m :desc-extra #(str % " " (str/trim line)))

                                       :else
                                       (assoc m :in-desc false)))
                                   {}
                                   lines)
                    pkg (:pkg parsed)
                    status (or (:status parsed) "")]
                (if (and pkg (str/includes? status "installed"))
                  (let [summary (or (:summary parsed) "")
                        full-desc (str/trim (str summary " " (or (:desc-extra parsed) "")))]
                    (assoc acc pkg {:version (:version parsed)
                                    :summary summary
                                    :search-text (str/lower-case full-desc)}))
                  acc)))
            {}
            stanzas)))

(def ^:private bin-dir-prefixes
  #{"bin" "sbin" "usr/bin" "usr/sbin" "usr/local/bin" "usr/local/sbin"})

(defn- normalize-abs-path [^String p]
  (let [trimmed (-> (or p "") (str/replace #"^/+" ""))]
    (str "/" trimmed)))

(defn parse-apk-installed-text
  "Parse Alpine /lib/apk/db/installed stanzas into {pkg {:version :summary :search-text :bins :paths}}."
  [^String text]
  (let [stanzas (str/split (or text "") #"\r?\n\r?\n+")]
    (reduce (fn [acc stanza]
              (let [lines (str/split-lines stanza)
                    parsed (reduce (fn [m line]
                                     (cond
                                       (str/starts-with? line "P:")
                                       (assoc m :pkg (str/trim (subs line 2)))

                                       (str/starts-with? line "V:")
                                       (assoc m :version (str/trim (subs line 2)))

                                       (str/starts-with? line "T:")
                                       (assoc m :summary (str/trim (subs line 2)))

                                       (str/starts-with? line "F:")
                                       (assoc m :cur-dir (-> (subs line 2) str/trim (str/replace #"^/+|/+$" "")))

                                       (str/starts-with? line "R:")
                                       (let [fname (str/trim (subs line 2))
                                             cur-dir (or (:cur-dir m) "")
                                             rel (if (str/blank? cur-dir) fname (str cur-dir "/" fname))
                                             abs-p (normalize-abs-path rel)]
                                         (cond-> (update m :paths conj abs-p)
                                           (contains? bin-dir-prefixes cur-dir)
                                           (update :bins conj fname)))

                                       :else m))
                                   {:paths #{} :bins []}
                                   lines)
                    pkg (:pkg parsed)]
                (if (not (str/blank? pkg))
                  (let [summary (or (:summary parsed) "")]
                    (assoc acc pkg {:version (:version parsed)
                                    :summary summary
                                    :search-text (str/lower-case summary)
                                    :bins (vec (distinct (:bins parsed)))
                                    :paths (:paths parsed)}))
                  acc)))
            {}
            stanzas)))

(defn- parse-pacman-sections [^String text]
  (loop [lines (str/split-lines (or text ""))
         cur-sec nil
         acc {}]
    (if (empty? lines)
      acc
      (let [line (str/trim (first lines))]
        (if (and (str/starts-with? line "%") (str/ends-with? line "%") (> (count line) 2))
          (recur (rest lines) (subs line 1 (dec (count line))) acc)
          (if (and cur-sec (not (str/blank? line)))
            (recur (rest lines) cur-sec (update acc cur-sec (fnil conj []) line))
            (recur (rest lines) cur-sec acc)))))))

(defn load-pacman-db
  "Load installed Arch packages from /var/lib/pacman/local/*/desc (+ optional files)."
  [^File local-dir]
  (if-not (.isDirectory local-dir)
    {}
    (reduce (fn [acc ^File pkg-dir]
              (if-not (.isDirectory pkg-dir)
                acc
                (let [^File desc-file (io/file pkg-dir "desc")]
                  (if-not (.isFile desc-file)
                    acc
                    (let [secs (parse-pacman-sections (slurp desc-file))
                          pkg (first (get secs "NAME"))
                          ver (first (get secs "VERSION"))
                          summary (or (first (get secs "DESC")) "")
                          ^File files-file (io/file pkg-dir "files")
                          file-lines (when (.isFile files-file)
                                       (get (parse-pacman-sections (slurp files-file)) "FILES"))
                          {:keys [paths bins]} (reduce (fn [m rel]
                                                         (let [rel-clean (str/replace rel #"^/+|/+$" "")]
                                                           (if (or (str/blank? rel-clean) (str/ends-with? rel "/"))
                                                             m
                                                             (let [abs-p (str "/" rel-clean)
                                                                   idx (.lastIndexOf rel-clean "/")]
                                                               (if (pos? idx)
                                                                 (let [d (subs rel-clean 0 idx)
                                                                       b (subs rel-clean (inc idx))]
                                                                   (cond-> (update m :paths conj abs-p)
                                                                     (contains? bin-dir-prefixes d)
                                                                     (update :bins conj b)))
                                                                 (update m :paths conj abs-p))))))
                                                       {:paths #{} :bins []}
                                                       (or file-lines []))]
                      (if pkg
                        (assoc acc pkg {:version ver
                                        :summary summary
                                        :search-text (str/lower-case summary)
                                        :bins (vec (distinct bins))
                                        :paths paths})
                        acc))))))
            {}
            (or (.listFiles local-dir) []))))

(defn load-rpm-db
  "Load installed RPM packages via rpm -qa."
  []
  (let [res (run-proc ["rpm" "-qa" "--qf" "%{NAME}\t%{VERSION}-%{RELEASE}\t%{SUMMARY}\n"] 1500)]
    (if-not (zero? (:exit res))
      {}
      (reduce (fn [acc line]
                (let [parts (str/split line #"\t" 3)]
                  (if (>= (count parts) 2)
                    (let [[pkg ver summary] parts
                          sum-str (or summary "")]
                      (assoc acc pkg {:version ver
                                      :summary sum-str
                                      :search-text (str/lower-case sum-str)}))
                    acc)))
              {}
              (str/split-lines (or (:out res) ""))))))

(defn load-pkg-db
  "Load installed package metadata for the detected package manager, memoized by [pm db-path mtime]."
  []
  (let [pm (detect-pm)
        db-path (case pm
                  :dpkg (dpkg-status-path)
                  :apk (apk-installed-path)
                  :pacman (pacman-local-path)
                  :rpm "/var/lib/rpm"
                  "")
        mtime (pkg-db-mtime)
        cached @pkg-db-cache]
    (if (and cached (= (:pm cached) pm) (= (:path cached) db-path) (= (:mtime cached) mtime))
      (:data cached)
      (let [data (case pm
                   :dpkg (let [^File f (io/file db-path)]
                           (if (.isFile f) (parse-dpkg-status-text (slurp f)) {}))
                   :apk (let [^File f (io/file db-path)]
                          (if (.isFile f) (parse-apk-installed-text (slurp f)) {}))
                   :pacman (load-pacman-db (io/file db-path))
                   :rpm (load-rpm-db)
                   :path {})]
        (reset! pkg-db-cache {:pm pm :path db-path :mtime mtime :data data})
        data))))

(defn- find-dpkg-list-file [^String pkg]
  (let [direct (io/file (str "/var/lib/dpkg/info/" pkg ".list"))]
    (if (.exists direct)
      direct
      (let [info-dir (io/file "/var/lib/dpkg/info")
            prefix (str pkg ":")]
        (when (.exists info-dir)
          (first (filter #(let [n (.getName ^File %)]
                            (and (str/starts-with? n prefix)
                                 (str/ends-with? n ".list")))
                         (or (.listFiles info-dir) []))))))))

(defn package-binaries
  "Extract verified PATH executable names owned by a package."
  ([pkg path-execs] (package-binaries pkg path-execs (load-pkg-db)))
  ([pkg path-execs pkg-db]
   (case (detect-pm)
     :dpkg (let [list-file (find-dpkg-list-file pkg)
                 lines (cond
                         list-file (str/split-lines (slurp list-file))
                         :else (let [res (run-proc ["dpkg-query" "-L" pkg] 1000)]
                                 (if (zero? (:exit res)) (str/split-lines (:out res)) [])))]
             (->> lines
                  (keep (fn [line]
                          (when-let [[_ bin-name] (re-matches #"^/(?:usr/)?(?:s?bin|lib/cargo/bin/coreutils)/([^/]+)$" line)]
                            (when (contains? path-execs bin-name)
                              bin-name))))
                  distinct
                  vec))
     (:apk :pacman) (->> (get-in pkg-db [pkg :bins])
                         (filter #(contains? path-execs %))
                         distinct
                         vec)
     :rpm (let [res (run-proc ["rpm" "-ql" pkg] 1000)]
            (if (zero? (:exit res))
              (->> (str/split-lines (:out res))
                   (keep (fn [line]
                           (when-let [[_ bin-name] (re-matches #"^/(?:usr/)?(?:local/)?s?bin/([^/]+)$" line)]
                             (when (contains? path-execs bin-name)
                               bin-name))))
                   distinct
                   vec)
              []))
     [])))

(defn- resolve-dpkg-provenance [exec-infos pkg-db]
  (let [paths-to-query (->> exec-infos
                            (mapcat (fn [{:keys [path realpath]}]
                                      (distinct (remove nil? [realpath path
                                                              (when (str/starts-with? (or path "") "/usr/")
                                                                (subs path 4))]))))
                            distinct
                            vec)]
    (if (empty? paths-to-query)
      {}
      (let [res (run-proc (into ["dpkg-query" "-S"] paths-to-query) 1500)
            path->pkg (reduce (fn [acc line]
                                (if-let [[_ pkgs-part p] (re-matches #"^([^:]+):\s+(/.*)$" (str/trim line))]
                                  (let [pkg (first (str/split pkgs-part #",\s*"))]
                                    (assoc acc p pkg))
                                  acc))
                              {}
                              (str/split-lines (or (:out res) "")))]
        (reduce (fn [acc {:keys [cmd path realpath]}]
                  (let [pkg (or (get path->pkg realpath)
                                (get path->pkg path)
                                (when (str/starts-with? (or path "") "/usr/")
                                  (get path->pkg (subs path 4))))
                        meta-info (when pkg (get pkg-db pkg))]
                    (assoc acc cmd (if pkg
                                     {:package pkg
                                      :manager "dpkg"
                                      :version (:version meta-info)
                                      :package_summary (:summary meta-info)}
                                     {:package nil
                                      :manager "path"
                                      :version nil
                                      :package_summary nil}))))
                {}
                exec-infos)))))

(defn- resolve-in-memory-provenance [pm-name exec-infos pkg-db]
  (let [path->pkg (reduce-kv (fn [acc pkg {:keys [paths]}]
                               (reduce (fn [m p]
                                         (let [m' (assoc m p pkg)]
                                           (if (str/starts-with? p "/usr/")
                                             (assoc m' (subs p 4) pkg)
                                             (assoc m' (str "/usr" p) pkg))))
                                       acc
                                       (or paths [])))
                             {}
                             pkg-db)
        bin->pkg (reduce-kv (fn [acc pkg {:keys [bins]}]
                              (reduce (fn [m b] (assoc m b pkg)) acc (or bins [])))
                            {}
                            pkg-db)]
    (reduce (fn [acc {:keys [cmd path realpath]}]
              (let [pkg (or (get path->pkg realpath)
                            (get path->pkg path)
                            (get bin->pkg cmd))
                    meta-info (when pkg (get pkg-db pkg))]
                (assoc acc cmd (if pkg
                                 {:package pkg
                                  :manager pm-name
                                  :version (:version meta-info)
                                  :package_summary (:summary meta-info)}
                                 {:package nil
                                  :manager "path"
                                  :version nil
                                  :package_summary nil}))))
            {}
            exec-infos)))

(defn- resolve-rpm-provenance [exec-infos pkg-db]
  (let [paths-to-query (->> exec-infos
                            (keep #(or (:realpath %) (:path %)))
                            distinct
                            vec)]
    (if (empty? paths-to-query)
      {}
      (let [res (run-proc (into ["rpm" "-qf" "--qf" "%{NAME}\n"] paths-to-query) 1500)
            lines (str/split-lines (or (:out res) ""))
            path->pkg (into {}
                            (keep (fn [[p line]]
                                    (let [l (str/trim line)]
                                      (when (and (not (str/blank? l))
                                                 (not (str/includes? l "is not owned by any package")))
                                        [p l])))
                                  (map vector paths-to-query lines)))]
        (reduce (fn [acc {:keys [cmd path realpath]}]
                  (let [pkg (or (get path->pkg realpath) (get path->pkg path))
                        meta-info (when pkg (get pkg-db pkg))]
                    (assoc acc cmd (if pkg
                                     {:package pkg
                                      :manager "rpm"
                                      :version (:version meta-info)
                                      :package_summary (:summary meta-info)}
                                     {:package nil
                                      :manager "path"
                                      :version nil
                                      :package_summary nil}))))
                {}
                exec-infos)))))

(defn resolve-provenance
  "Batch-resolve owning package metadata for verified candidate paths across supported PMs."
  ([exec-infos] (resolve-provenance exec-infos (load-pkg-db)))
  ([exec-infos pkg-db]
   (case (detect-pm)
     :dpkg (resolve-dpkg-provenance exec-infos pkg-db)
     :apk (resolve-in-memory-provenance "apk" exec-infos pkg-db)
     :pacman (resolve-in-memory-provenance "pacman" exec-infos pkg-db)
     :rpm (resolve-rpm-provenance exec-infos pkg-db)
     (reduce (fn [acc {:keys [cmd]}]
               (assoc acc cmd {:package nil
                               :manager "path"
                               :version nil
                               :package_summary nil}))
             {}
             exec-infos))))
