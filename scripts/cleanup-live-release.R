#!/usr/bin/env Rscript
# Cleanup for SATVILab/projr-live-release-fixture.
# Implements step 5 of SATVILab/projr/.github/live-release-fixture.md.

stop_msg <- function(...) {
  stop(paste0(...), call. = FALSE)
}

fixture_repo <- Sys.getenv("PROJR_FIXTURE_REPO", unset = "")
github_repo <- Sys.getenv("GITHUB_REPOSITORY", unset = "")
token <- Sys.getenv("GITHUB_PAT", unset = "")
records_file <- Sys.getenv("PROJR_RECORDS_FILE", unset = "")

if (!nzchar(fixture_repo) || !identical(github_repo, fixture_repo)) {
  stop_msg(
    "Refusing cleanup: GITHUB_REPOSITORY ('",
    github_repo,
    "') does not match PROJR_FIXTURE_REPO ('",
    fixture_repo,
    "')."
  )
}
if (!nzchar(records_file) || !file.exists(records_file)) {
  cat("No ownership records file found; nothing to clean up.\n")
  quit(save = "no", status = 0L)
}
if (!nzchar(token)) {
  stop_msg("GITHUB_PAT is not set for cleanup.")
}

records <- jsonlite::read_json(records_file, simplifyVector = FALSE)
if (!identical(records$repo, github_repo)) {
  stop_msg(
    "Records file repo ('",
    records$repo,
    "') does not match GITHUB_REPOSITORY ('",
    github_repo,
    "')."
  )
}

projr_ns <- asNamespace("projr")
gh_request <- projr_ns$.gh_request
gh_response_json <- projr_ns$.gh_response_json

api_base <- "https://api.github.com"
api_headers <- c(
  Accept = "application/vnd.github+json",
  Authorization = paste("token", token)
)

gh_get <- function(path) {
  gh_request("GET", paste0(api_base, path), api_headers)
}

gh_delete <- function(path) {
  gh_request("DELETE", paste0(api_base, path), api_headers)
}

errors <- character()

# Clean up recorded releases by ID after verifying their tag_name.
for (rel in records$releases) {
  rel_path <- sprintf("/repos/%s/releases/%s", github_repo, rel$id)
  check <- gh_get(rel_path)
  if (check$status == 404L) {
    cat(sprintf("Release %s (id=%s) already absent.\n", rel$tag, rel$id))
    next
  }
  if (check$status != 200L) {
    errors <- c(
      errors,
      sprintf(
        "Unexpected HTTP %d inspecting release %s (id=%s)",
        check$status,
        rel$tag,
        rel$id
      )
    )
    next
  }
  obj <- gh_response_json(check)
  if (!identical(obj$tag_name, rel$tag)) {
    errors <- c(
      errors,
      sprintf(
        "Release id=%s tag mismatch: expected '%s', got '%s'; refusing to delete",
        rel$id,
        rel$tag,
        obj$tag_name
      )
    )
    next
  }
  del <- gh_delete(rel_path)
  if (!del$status %in% c(204L, 404L)) {
    errors <- c(
      errors,
      sprintf(
        "Unexpected HTTP %d deleting release %s (id=%s)",
        del$status,
        rel$tag,
        rel$id
      )
    )
    next
  }
  verify <- gh_get(rel_path)
  if (verify$status != 404L) {
    errors <- c(
      errors,
      sprintf(
        "Release %s (id=%s) still present after deletion (HTTP %d)",
        rel$tag,
        rel$id,
        verify$status
      )
    )
    next
  }
  cat(sprintf("Deleted and verified absence of release %s (id=%s).\n", rel$tag, rel$id))
}

# Clean up recorded tags by exact ref after verifying ref and target SHA.
for (tag_rec in records$tags) {
  tag_enc <- utils::URLencode(tag_rec$tag, reserved = TRUE)
  get_path <- sprintf("/repos/%s/git/ref/tags/%s", github_repo, tag_enc)
  del_path <- sprintf("/repos/%s/git/refs/tags/%s", github_repo, tag_enc)
  check <- gh_get(get_path)
  if (check$status == 404L) {
    cat(sprintf("Tag ref %s already absent.\n", tag_rec$ref))
    next
  }
  if (check$status != 200L) {
    errors <- c(
      errors,
      sprintf(
        "Unexpected HTTP %d inspecting tag ref %s",
        check$status,
        tag_rec$ref
      )
    )
    next
  }
  obj <- gh_response_json(check)
  if (
    !identical(obj$ref, tag_rec$ref) ||
      !identical(obj$object$sha, tag_rec$sha)
  ) {
    errors <- c(
      errors,
      sprintf(
        "Tag ref %s mismatch (got ref='%s', sha='%s', expected sha='%s'); refusing to delete",
        tag_rec$ref,
        obj$ref,
        obj$object$sha,
        tag_rec$sha
      )
    )
    next
  }
  del <- gh_delete(del_path)
  if (!del$status %in% c(204L, 404L)) {
    errors <- c(
      errors,
      sprintf(
        "Unexpected HTTP %d deleting tag ref %s",
        del$status,
        tag_rec$ref
      )
    )
    next
  }
  verify <- gh_get(get_path)
  if (verify$status != 404L) {
    errors <- c(
      errors,
      sprintf(
        "Tag ref %s still present after deletion (HTTP %d)",
        tag_rec$ref,
        verify$status
      )
    )
    next
  }
  cat(sprintf("Deleted and verified absence of tag ref %s.\n", tag_rec$ref))
}

if (length(errors) > 0L) {
  stop_msg("Cleanup encountered errors:\n- ", paste(errors, collapse = "\n- "))
}

cat("Cleanup complete: all owned releases and tags verified absent.\n")
