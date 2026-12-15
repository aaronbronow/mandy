(ns mandy.shims
  (:require [clojure.java.io :as io]
            [clojure.string :as str])
  (:import [java.io File]))

(defn load-resource-or-file
  "Read an embedded classpath resource first, falling back to MANDY_ROOT or CWD file."
  [^String res-path ^String rel-disk-path]
  (or (when-let [r (io/resource res-path)]
        (try (slurp r :encoding "UTF-8") (catch Exception _ nil)))
      (some (fn [base]
              (when-not (str/blank? base)
                (let [^File f (io/file base rel-disk-path)]
                  (when (and (.exists f) (.isFile f))
                    (try (slurp f :encoding "UTF-8") (catch Exception _ nil))))))
            [(System/getenv "MANDY_ROOT") (System/getProperty "user.dir")])))

(defn- sh-single-quote [^String s]
  (str "'" (str/replace s "'" "'\\''") "'"))

(defn init-script
  "Return the embedded shell command_not_found script for bash or zsh, or nil if unsupported."
  ([shell] (init-script shell nil))
  ([shell bin-override]
   (let [sh-l (some-> shell str/trim str/lower-case)
         base (case sh-l
                "bash" (load-resource-or-file "shims/mandy-cnf.sh" "adapters/bash/mandy-cnf.sh")
                "zsh" (load-resource-or-file "shims/mandy-cnf.zsh" "adapters/zsh/mandy-cnf.zsh")
                nil)]
     (when base
       (if (str/blank? bin-override)
         base
         (str "export MANDY_BIN=" (sh-single-quote bin-override) "\n" base))))))

(defn strip-frontmatter
  "Remove leading YAML --- frontmatter block from a SKILL.md string."
  [^String text]
  (if-let [[_ body] (re-matches #"(?s)^---\s*\r?\n.*?\r?\n---\s*\r?\n(.*)$" (or text ""))]
    (str/replace-first body #"^\r?\n+" "")
    (or text "")))

(defn load-skill
  "Load embedded runtime skill (:mcp or :hooks), optionally stripping YAML frontmatter."
  ([mode] (load-skill mode false))
  ([mode body-only?]
   (let [m (cond
             (keyword? mode) mode
             (= "hooks" (some-> mode str str/trim str/lower-case)) :hooks
             (= "mcp" (some-> mode str str/trim str/lower-case)) :mcp
             :else nil)
         raw (case m
               :mcp (load-resource-or-file "shims/skill-mcp.md" "skills/mandy-cli-discovery/SKILL.md")
               :hooks (load-resource-or-file "shims/skill-hooks.md" "skills/mandy-ubuntu-hooks/SKILL.md")
               nil)]
     (when raw
       (if body-only? (strip-frontmatter raw) raw)))))
