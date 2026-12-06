#!/usr/bin/env Rscript
# Live GitHub Releases fixture test for SATVILab/projr.
# Implements steps 1-4 of SATVILab/projr/.github/live-release-fixture.md.

stop_msg <- function(...) {
  stop(paste0(...), call. = FALSE)
}

fixture_repo <- Sys.getenv("PROJR_FIXTURE_REPO", unset = "")
github_repo <- Sys.getenv("GITHUB_REPOSITORY", unset = "")
commit_sha <- Sys.getenv("GITHUB_SHA", unset = "")
token <- Sys.getenv("GITHUB_PAT", unset = "")

# Step 1: Validate fixture repository identity and invocation inputs.
if (!nzchar(fixture_repo) || !identical(github_repo, fixture_repo)) {
  stop_msg(
    "Refusing to run: GITHUB_REPOSITORY ('",
    github_repo,
    "') does not match PROJR_FIXTURE_REPO ('",
    fixture_repo,
    "')."
  )
}
if (!grepl("^[0-9a-f]{40}$", commit_sha)) {
  stop_msg("GITHUB_SHA is missing or not a 40-character commit SHA.")
}
if (!nzchar(token)) {
  stop_msg("GITHUB_PAT is not set.")
}

projr_ns <- asNamespace("projr")
gh_request <- projr_ns$.gh_request
gh_response_json <- projr_ns$.gh_response_json
gh_release_create <- projr_ns$.gh_release_create_httr
gh_asset_upload <- projr_ns$.gh_release_asset_upload_httr
remote_ls_final <- projr_ns$.remote_ls_final_github_httr
remote_file_get <- projr_ns$.remote_file_get_all_github_httr

api_base <- "https://api.github.com"
api_headers <- c(
  Accept = "application/vnd.github+json",
  Authorization = paste("token", token)
)

gh_get <- function(path) {
  gh_request("GET", paste0(api_base, path), api_headers)
}

gh_post_json <- function(path, body) {
  gh_request(
    "POST",
    paste0(api_base, path),
    c(api_headers, "Content-Type" = "application/json"),
    body_json = body
  )
}

gh_delete <- function(path) {
  gh_request("DELETE", paste0(api_base, path), api_headers)
}

# Fresh UUID per invocation; base tag projr-test-<UUID>, isolation tags -a / -b.
invocation_uuid <- uuid::UUIDgenerate(use.time = FALSE)
base_tag <- paste0("projr-test-", invocation_uuid)
tag_a <- paste0(base_tag, "-a")
tag_b <- paste0(base_tag, "-b")

runner_temp <- Sys.getenv("RUNNER_TEMP", unset = tempdir())
dir.create(runner_temp, recursive = TRUE, showWarnings = FALSE)
records_file <- file.path(
  runner_temp,
  paste0("projr-live-release-", invocation_uuid, ".json")
)

records <- list(
  repo = github_repo,
  sha = commit_sha,
  invocation_uuid = invocation_uuid,
  tags = list(),
  releases = list()
)

save_records <- function() {
  jsonlite::write_json(records, records_file, auto_unbox = TRUE, pretty = TRUE)
}

save_records()

github_output <- Sys.getenv("GITHUB_OUTPUT", unset = "")
if (nzchar(github_output)) {
  cat(
    paste0("records_file=", records_file, "\n"),
    file = github_output,
    append = TRUE
  )
}

cat(sprintf(
  "Invocation %s on %s @ %s\n",
  invocation_uuid,
  github_repo,
  commit_sha
))

# Step 2: Confirm absence, create lightweight tag, then prerelease, recording
# ownership immediately after each confirmed creation.
create_owned_release <- function(tag) {
  tag_enc <- utils::URLencode(tag, reserved = TRUE)
  rel_path <- sprintf("/repos/%s/releases/tags/%s", github_repo, tag_enc)
  ref_path <- sprintf("/repos/%s/git/ref/tags/%s", github_repo, tag_enc)

  rel_check <- gh_get(rel_path)
  if (rel_check$status != 404L) {
    stop_msg(
      "Collision or unexpected status checking release absence for tag '",
      tag,
      "': HTTP ",
      rel_check$status
    )
  }

  ref_check <- gh_get(ref_path)
  if (ref_check$status != 404L) {
    stop_msg(
      "Collision or unexpected status checking tag ref absence for tag '",
      tag,
      "': HTTP ",
      ref_check$status
    )
  }

  full_ref <- paste0("refs/tags/", tag)
  ref_resp <- gh_post_json(
    sprintf("/repos/%s/git/refs", github_repo),
    list(ref = full_ref, sha = commit_sha)
  )
  if (ref_resp$status != 201L) {
    stop_msg(
      "Failed to create lightweight tag '",
      tag,
      "': HTTP ",
      ref_resp$status
    )
  }
  ref_obj <- gh_response_json(ref_resp)
  if (
    !identical(ref_obj$ref, full_ref) ||
      !identical(ref_obj$object$sha, commit_sha)
  ) {
    stop_msg(
      "Ambiguous tag creation response for '",
      tag,
      "' (ref='",
      ref_obj$ref,
      "', sha='",
      ref_obj$object$sha,
      "')."
    )
  }
  records$tags[[length(records$tags) + 1L]] <<- list(
    tag = tag,
    ref = ref_obj$ref,
    sha = ref_obj$object$sha
  )
  save_records()
  cat(sprintf("Created owned tag %s -> %s\n", ref_obj$ref, ref_obj$object$sha))

  release <- gh_release_create(
    repo = github_repo,
    tag = tag,
    description = paste("projr live fixture test", invocation_uuid),
    token = token,
    draft = FALSE,
    prerelease = TRUE,
    target_commitish = commit_sha
  )
  if (
    is.null(release$id) ||
      !identical(release$tag_name, tag) ||
      !isTRUE(release$prerelease)
  ) {
    stop_msg("Ambiguous release creation response for tag '", tag, "'.")
  }
  records$releases[[length(records$releases) + 1L]] <<- list(
    id = release$id,
    tag = release$tag_name
  )
  save_records()
  cat(sprintf(
    "Created owned prerelease %s (id=%s)\n",
    release$tag_name,
    release$id
  ))
  release
}

# Step 3: Two binary files with the same basename and different bytes.
work_dir <- file.path(runner_temp, paste0("projr-work-", invocation_uuid))
dir_a <- file.path(work_dir, "src-a")
dir_b <- file.path(work_dir, "src-b")
dl_a <- file.path(work_dir, "dl-a")
dl_b <- file.path(work_dir, "dl-b")
dl_b2 <- file.path(work_dir, "dl-b-after-delete")
for (d in c(dir_a, dir_b, dl_a, dl_b, dl_b2)) {
  dir.create(d, recursive = TRUE, showWarnings = FALSE)
}

asset_name <- "payload.bin"
file_a <- file.path(dir_a, asset_name)
file_b <- file.path(dir_b, asset_name)

bytes_a <- as.raw(c(0x00, 0x01, 0x02, 0xff, 0xfe, 0x10, 0x20, 0x30))
bytes_a <- c(bytes_a, charToRaw(paste0("release-A:", invocation_uuid)), as.raw(0x00))
bytes_b <- as.raw(c(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0xff))
bytes_b <- c(bytes_b, charToRaw(paste0("release-B-distinct:", invocation_uuid)), as.raw(c(0xde, 0xad, 0xbe, 0xef)))

writeBin(bytes_a, file_a)
writeBin(bytes_b, file_b)

size_a <- file.size(file_a)
size_b <- file.size(file_b)
sha_a <- digest::digest(file = file_a, algo = "sha256")
sha_b <- digest::digest(file = file_b, algo = "sha256")
if (identical(sha_a, sha_b) || identical(size_a, size_b)) {
  stop_msg("Test payloads A and B must differ in size and SHA-256.")
}

rel_a <- create_owned_release(tag_a)
gh_asset_upload(
  repo = github_repo,
  tag = tag_a,
  file_path = file_a,
  asset_name = asset_name,
  overwrite = FALSE,
  token = token
)

rel_b <- create_owned_release(tag_b)
gh_asset_upload(
  repo = github_repo,
  tag = tag_b,
  file_path = file_b,
  asset_name = asset_name,
  overwrite = FALSE,
  token = token
)

verify_release_asset <- function(tag, dest_dir, expected_size, expected_sha, expected_bytes) {
  listed <- remote_ls_final(repo = github_repo, tag = tag, token = token)
  if (!identical(listed, asset_name)) {
    stop_msg(
      "Expected asset '",
      asset_name,
      "' on tag '",
      tag,
      "', got: ",
      paste(listed, collapse = ", ")
    )
  }
  remote_file_get(
    repo = github_repo,
    tag = tag,
    fn = asset_name,
    dest_dir = dest_dir,
    token = token
  )
  downloaded <- file.path(dest_dir, asset_name)
  if (!file.exists(downloaded)) {
    stop_msg("Downloaded file missing for tag '", tag, "': ", downloaded)
  }
  actual_size <- file.size(downloaded)
  actual_sha <- digest::digest(file = downloaded, algo = "sha256")
  actual_bytes <- readBin(downloaded, what = "raw", n = actual_size + 1L)
  if (
    !identical(actual_size, expected_size) ||
      !identical(actual_sha, expected_sha) ||
      !identical(actual_bytes, expected_bytes)
  ) {
    stop_msg(
      "Payload mismatch on tag '",
      tag,
      "': expected size=",
      expected_size,
      " sha256=",
      expected_sha,
      "; got size=",
      actual_size,
      " sha256=",
      actual_sha
    )
  }
  cat(sprintf(
    "Verified %s/%s (%d bytes, sha256=%s)\n",
    tag,
    asset_name,
    actual_size,
    actual_sha
  ))
}

verify_release_asset(tag_a, dl_a, size_a, sha_a, bytes_a)
verify_release_asset(tag_b, dl_b, size_b, sha_b, bytes_b)

# Step 4: Delete A's recorded release and tag, confirm absence, then re-verify B.
del_rel_a <- gh_delete(sprintf("/repos/%s/releases/%s", github_repo, rel_a$id))
if (!del_rel_a$status %in% c(204L, 404L)) {
  stop_msg(
    "Failed to delete release A (id=",
    rel_a$id,
    ", tag='",
    tag_a,
    "'): HTTP ",
    del_rel_a$status
  )
}
tag_a_enc <- utils::URLencode(tag_a, reserved = TRUE)
del_ref_a <- gh_delete(sprintf("/repos/%s/git/refs/tags/%s", github_repo, tag_a_enc))
if (!del_ref_a$status %in% c(204L, 404L)) {
  stop_msg(
    "Failed to delete tag ref A ('",
    tag_a,
    "'): HTTP ",
    del_ref_a$status
  )
}

check_rel_a <- gh_get(sprintf("/repos/%s/releases/%s", github_repo, rel_a$id))
if (check_rel_a$status != 404L) {
  stop_msg("Release A still present after deletion: HTTP ", check_rel_a$status)
}
check_ref_a <- gh_get(sprintf("/repos/%s/git/ref/tags/%s", github_repo, tag_a_enc))
if (check_ref_a$status != 404L) {
  stop_msg("Tag ref A still present after deletion: HTTP ", check_ref_a$status)
}
cat(sprintf("Deleted and confirmed absence of A (%s, id=%s)\n", tag_a, rel_a$id))

# Re-list and re-download B into a fresh empty directory and verify original bytes.
verify_release_asset(tag_b, dl_b2, size_b, sha_b, bytes_b)

cat(sprintf(
  "PASS [github-releases]: created %s and %s, verified isolation after deleting A\n",
  tag_a,
  tag_b
))
