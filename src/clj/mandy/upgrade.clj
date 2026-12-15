(ns mandy.upgrade
  (:require [cheshire.core :as json]
            [clojure.java.io :as io]
            [clojure.string :as str]
            [mandy.strategy :as strategy])
  (:import [java.io File]
           [java.lang ProcessHandle]
           [java.nio.file CopyOption Files LinkOption Path Paths StandardCopyOption]
           [java.security MessageDigest]
           [java.util.concurrent TimeUnit]))

(def ^:private repo-owner "aaronbronow")
(def ^:private repo-name "mandy")

(defn- run-proc
  "Run external command with closed stdin and timeout, returning {:exit :out :err}."
  [cmd-vec timeout-ms]
  (try
    (let [pb (ProcessBuilder. ^java.util.List (mapv str cmd-vec))
          proc (.start pb)]
      (.close (.getOutputStream proc))
      (let [out-fut (future (slurp (.getInputStream proc) :encoding "UTF-8"))
            err-fut (future (slurp (.getErrorStream proc) :encoding "UTF-8"))
            finished? (.waitFor proc (long timeout-ms) TimeUnit/MILLISECONDS)]
        (if finished?
          {:exit (.exitValue proc) :out @out-fut :err @err-fut}
          (do (.destroyForcibly proc)
              (future-cancel out-fut)
              (future-cancel err-fut)
              {:exit 124 :out "" :err "Timed out"}))))
    (catch Exception e
      {:exit 127 :out "" :err (.getMessage e)})))

(defn- which-bin? [bin]
  (some (fn [dir]
          (let [^File f (io/file dir bin)]
            (and (.exists f) (.isFile f) (.canExecute f))))
        (str/split (or (System/getenv "PATH") "") (re-pattern File/pathSeparator))))

(defn parse-semver
  "Parse vX.Y.Z or X.Y.Z into [major minor patch] integer vector."
  [s]
  (let [cleaned (-> (or s "")
                    str/trim
                    (str/replace #"^[vV]" "")
                    (str/replace #"-.*$" ""))]
    (when-let [[_ ma mi pa] (re-matches #"(\d+)\.(\d+)\.(\d+)" cleaned)]
      [(Integer/parseInt ma) (Integer/parseInt mi) (Integer/parseInt pa)])))

(defn version-newer?
  "Return true if latest SemVer is strictly newer than current SemVer."
  [latest current]
  (let [lv (parse-semver latest)
        cv (parse-semver current)]
    (boolean (and lv cv (pos? (compare lv cv))))))

(defn detect-platform
  "Return release platform string (e.g. linux-x64, linux-arm64, darwin-arm64)."
  []
  (let [os-raw (str/lower-case (or (System/getProperty "os.name") ""))
        arch-raw (str/lower-case (or (System/getProperty "os.arch") ""))
        os-name (cond
                  (str/includes? os-raw "mac") "darwin"
                  (str/includes? os-raw "darwin") "darwin"
                  :else "linux")
        arch-name (cond
                    (or (= arch-raw "amd64") (= arch-raw "x86_64")) "x64"
                    (or (= arch-raw "aarch64") (= arch-raw "arm64")) "arm64"
                    :else arch-raw)]
    (str os-name "-" arch-name)))

(defn detect-current-executable
  "Resolve target executable path (MANDY_UPGRADE_TARGET override or running binary)."
  []
  (if-let [override (not-empty (System/getenv "MANDY_UPGRADE_TARGET"))]
    override
    (let [^File proc-exe (io/file "/proc/self/exe")]
      (or (when (.exists proc-exe)
            (try (.toString (Files/readSymbolicLink (.toPath proc-exe)))
                 (catch Exception _ nil)))
          (try
            (let [cmd-opt (.command (.info (ProcessHandle/current)))]
              (when (.isPresent cmd-opt)
                (.get cmd-opt)))
            (catch Exception _ nil))))))

(defn jvm-or-dev-exec?
  "Return true if running under java/clojure rather than a compiled mandy binary."
  [exec-path]
  (if (not-empty (System/getenv "MANDY_UPGRADE_TARGET"))
    false
    (or (str/blank? exec-path)
        (let [base (.getName (io/file exec-path))]
          (boolean (re-matches #"(?i)(?:java|clojure|clj)(?:\.exe)?" base))))))

(defn sha256-file
  "Compute lowercase hex SHA-256 digest of a file."
  [^File f]
  (let [md (MessageDigest/getInstance "SHA-256")
        buf (byte-array 8192)]
    (with-open [is (io/input-stream f)]
      (loop []
        (let [n (.read is buf)]
          (when (pos? n)
            (.update md buf 0 n)
            (recur)))))
    (apply str (map #(format "%02x" (bit-and % 0xff)) (.digest md)))))

(defn parse-sha256sums
  "Parse sha256sum output into {filename sha256_hex}."
  [^String text]
  (reduce (fn [acc line]
            (if-let [[_ hex fname] (re-matches #"^\s*([a-fA-F0-9]{64})\s+[* ]?(.+?)\s*$" line)]
              (let [base (.getName (io/file fname))]
                (-> acc
                    (assoc fname (str/lower-case hex))
                    (assoc base (str/lower-case hex))))
              acc))
          {}
          (str/split-lines (or text ""))))

(defn fetch-latest-version
  "Fetch latest release tag (e.g. v0.6.0) from MANDY_UPGRADE_BASE_URL/latest.txt or GitHub redirect."
  [base-url]
  (if-not (str/blank? base-url)
    (let [url (str (str/replace base-url #"/+$" "") "/latest.txt")
          res (run-proc ["curl" "-fsSL" "--max-time" "15" url] 16000)]
      (when (zero? (:exit res))
        (let [v (str/trim (:out res))]
          (when-not (str/blank? v)
            (if (str/starts-with? v "v") v (str "v" v))))))
    (let [url (str "https://github.com/" repo-owner "/" repo-name "/releases/latest")
          res (run-proc ["curl" "-fsSLI" "--max-time" "15" "-o" "/dev/null" "-w" "%{url_effective}" url] 16000)]
      (when (zero? (:exit res))
        (when-let [[_ tag] (re-find #"/releases/tag/([^/\s]+)" (str/trim (:out res)))]
          tag)))))

(defn- delete-tree! [^File f]
  (when (.exists f)
    (when (.isDirectory f)
      (doseq [^File child (or (.listFiles f) [])]
        (delete-tree! child)))
    (.delete f)))

(defn- atomic-replace! [^File src ^File dst]
  (let [^File parent (.getParentFile (.getAbsoluteFile dst))
        ^File staged (File/createTempFile ".mandy-upgrade-" ".tmp" parent)]
    (try
      (Files/copy (.toPath src) (.toPath staged)
                  ^"[Ljava.nio.file.CopyOption;" (into-array CopyOption [StandardCopyOption/REPLACE_EXISTING]))
      (.setExecutable staged true false)
      (try
        (Files/move (.toPath staged) (.toPath dst)
                    ^"[Ljava.nio.file.CopyOption;" (into-array CopyOption [StandardCopyOption/ATOMIC_MOVE StandardCopyOption/REPLACE_EXISTING]))
        (catch Exception _
          (Files/move (.toPath staged) (.toPath dst)
                      ^"[Ljava.nio.file.CopyOption;" (into-array CopyOption [StandardCopyOption/REPLACE_EXISTING]))))
      (catch Exception e
        (.delete staged)
        (throw e)))))

(defn run-upgrade!
  "Check for or apply a verified self-upgrade from GitHub Releases (or MANDY_UPGRADE_BASE_URL)."
  [{:keys [check? version dry-run? json?]}]
  (let [current (strategy/app-version)
        platform (detect-platform)
        base-url (not-empty (System/getenv "MANDY_UPGRADE_BASE_URL"))]
    (if-not (which-bin? "curl")
      (do (binding [*out* *err*]
            (println "Error: 'curl' is required for mandy upgrade."))
          1)
      (let [target-tag (if-not (str/blank? version)
                         (let [v (str/trim version)]
                           (if (str/starts-with? v "v") v (str "v" v)))
                         (fetch-latest-version base-url))]
        (if (str/blank? target-tag)
          (do (binding [*out* *err*]
                (println "Error: Could not determine latest Mandy release version."))
              1)
          (let [target-ver (str/replace target-tag #"^[vV]" "")
                newer? (version-newer? target-ver current)]
            (if check?
              (do
                (if json?
                  (println (json/generate-string {:current current
                                                  :latest target-ver
                                                  :update_available newer?
                                                  :platform platform}))
                  (if newer?
                    (println (str "Update available: v" current " -> v" target-ver " (" platform "). Run 'mandy upgrade' to install."))
                    (println (str "mandy v" current " is up to date (" platform ")."))))
                (flush)
                0)
              (let [target-bin-path (detect-current-executable)]
                (cond
                  (jvm-or-dev-exec? target-bin-path)
                  (do (binding [*out* *err*]
                        (println "Refusing self-upgrade: running from JVM/dev checkout. Use 'git pull && make mandy' instead."))
                      1)

                  (and (not newer?) (str/blank? version))
                  (do (println (str "mandy v" current " is already up to date."))
                      0)

                  :else
                  (let [tarball-name (str "mandy-v" target-ver "-" platform ".tar.gz")
                        dl-base (if base-url
                                  (str/replace base-url #"/+$" "")
                                  (str "https://github.com/" repo-owner "/" repo-name "/releases/download/" target-tag))
                        tarball-url (str dl-base "/" tarball-name)
                        sums-url (str dl-base "/SHA256SUMS.txt")
                        ^File target-bin (.getAbsoluteFile (io/file target-bin-path))
                        ^File target-dir (.getParentFile target-bin)]
                    (cond
                      dry-run?
                      (do (println (str "[dry-run] Target binary : " (.getAbsolutePath target-bin)))
                          (println (str "[dry-run] Tarball URL   : " tarball-url))
                          (println (str "[dry-run] Checksums URL : " sums-url))
                          0)

                      (or (nil? target-dir) (not (.canWrite target-dir)))
                      (do (binding [*out* *err*]
                            (println (str "Error: Install directory '" (some-> target-dir .getAbsolutePath)
                                          "' is not writable. Re-run with sudo or use scripts/install.sh.")))
                          1)

                      :else
                      (let [^Path tmp-path (Files/createTempDirectory "mandy-upgrade-" (make-array java.nio.file.attribute.FileAttribute 0))
                            ^File tmp-dir (.toFile tmp-path)
                            ^File tar-file (io/file tmp-dir tarball-name)
                            ^File sums-file (io/file tmp-dir "SHA256SUMS.txt")]
                        (try
                          (let [r1 (run-proc ["curl" "-fsSL" "--max-time" "60" "-o" (.getAbsolutePath tar-file) tarball-url] 65000)
                                r2 (run-proc ["curl" "-fsSL" "--max-time" "30" "-o" (.getAbsolutePath sums-file) sums-url] 35000)]
                            (cond
                              (not (zero? (:exit r1)))
                              (do (binding [*out* *err*]
                                    (println (str "Error downloading " tarball-url ": " (str/trim (:err r1)))))
                                  1)

                              (not (zero? (:exit r2)))
                              (do (binding [*out* *err*]
                                    (println (str "Error downloading " sums-url ": " (str/trim (:err r2)))))
                                  1)

                              :else
                              (let [sums-map (parse-sha256sums (slurp sums-file :encoding "UTF-8"))
                                    expected-sha (get sums-map tarball-name)
                                    actual-sha (sha256-file tar-file)]
                                (cond
                                  (str/blank? expected-sha)
                                  (do (binding [*out* *err*]
                                        (println (str "Error: Checksum entry for '" tarball-name "' missing from SHA256SUMS.txt.")))
                                      1)

                                  (not= expected-sha actual-sha)
                                  (do (binding [*out* *err*]
                                        (println (str "Error: SHA-256 mismatch for " tarball-name " (expected " expected-sha ", got " actual-sha ").")))
                                      1)

                                  :else
                                  (let [^File extract-dir (io/file tmp-dir "extract")
                                        _ (.mkdirs extract-dir)
                                        untar (run-proc ["tar" "-xzf" (.getAbsolutePath tar-file) "-C" (.getAbsolutePath extract-dir)] 30000)
                                        ^File new-bin (io/file extract-dir "bin" "mandy")
                                        ^File new-ui (io/file extract-dir "bin" "mandy-ui")
                                        ^File old-ui (io/file target-dir "mandy-ui")]
                                    (if-not (and (zero? (:exit untar)) (.isFile new-bin))
                                      (do (binding [*out* *err*]
                                            (println "Error: Failed to extract bin/mandy from release tarball."))
                                          1)
                                      (do
                                        (.setExecutable new-bin true false)
                                        (let [ver-check (run-proc [(.getAbsolutePath new-bin) "--version"] 10000)]
                                          (if-not (and (zero? (:exit ver-check))
                                                       (str/includes? (or (:out ver-check) "") target-ver))
                                            (do (binding [*out* *err*]
                                                  (println (str "Error: Extracted binary failed '--version' verification: " (str/trim (str (:out ver-check) " " (:err ver-check))))))
                                                1)
                                            (do
                                              (atomic-replace! new-bin target-bin)
                                              (when (and (.exists old-ui) (.isFile new-ui))
                                                (atomic-replace! new-ui old-ui))
                                              (println (str "Upgraded mandy: v" current " -> v" target-ver " (" (.getAbsolutePath target-bin) ")"))
                                              0))))))))))
                          (finally
                            (delete-tree! tmp-dir)))))))))))))))
