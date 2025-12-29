#!/bin/bash
#
# Fetch avatar images for all committers in a git repository.
#
# Usage: ./avatar-fetcher.sh [options] [repo-path] [output-dir]
#
# Options:
#   -s, --sources SOURCES   Comma-separated list of sources to try, in order.
#                           Available: api,noreply,name,gravatar
#                           Default: gravatar
#   -a, --all               Save from ALL sources to separate subfolders
#
# Examples:
#   ./avatar-fetcher.sh                                    # Gravatar only
#   ./avatar-fetcher.sh -s api,noreply,name,gravatar .     # Try all GitHub methods first
#   ./avatar-fetcher.sh -s name,gravatar ./repo ./avatars  # Try name then gravatar
#   ./avatar-fetcher.sh -a -s api,gravatar ./repo ./out    # Save both to out/api/ and out/gravatar/
#
# Sources:
#   api      - GitHub API: looks up email->username from repo commits
#   noreply  - Extract username from GitHub noreply emails
#   name     - Try git committer name as GitHub username  
#   gravatar - Gravatar via email hash
#
# Set GITHUB_TOKEN env var for better GitHub API rate limits.

SOURCES="gravatar"
SAVE_ALL=false
SAVE_DUPES=false

while [[ "$1" == -* ]]; do
    case "$1" in
        -s|--sources) SOURCES="$2"; shift 2 ;;
        -a|--all) SAVE_ALL=true; shift ;;
        -d|--duplicates) SAVE_DUPES=true; shift ;;
        -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

REPO_PATH="${1:-.}"
OUTPUT_DIR="${2:-./avatars}"
SIZE=256

[[ -d "$REPO_PATH/.git" || -f "$REPO_PATH/HEAD" ]] || { echo "Not a git repo: $REPO_PATH"; exit 1; }

OUTPUT_DIR="$(mkdir -p "$OUTPUT_DIR" && cd "$OUTPUT_DIR" && pwd)"
cd "$REPO_PATH" || exit 1

declare -A email_to_github

if [[ "$SOURCES" == *"api"* ]]; then
    remote_url=$(git remote get-url origin 2>/dev/null)
    if [[ "$remote_url" =~ github\.com[:/]([^/]+)/([^/.]+) ]]; then
        repo="${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
        echo "GitHub repo: $repo"
        
        auth=""
        [[ -n "$GITHUB_TOKEN" ]] && auth="Authorization: Bearer $GITHUB_TOKEN"
        
        for page in {1..10}; do
            resp=$(curl -sf -H "$auth" "https://api.github.com/repos/${repo}/commits?per_page=100&page=$page")
            [[ -z "$resp" ]] && break
            
            while IFS='|' read -r login email; do
                [[ -n "$email" && -n "$login" && "$login" != "web-flow" ]] && email_to_github["$email"]="$login"
            done < <(echo "$resp" | grep -oP '"(login|email)"\s*:\s*"[^"]*"' | \
                paste - - | sed 's/"login"\s*:\s*"\([^"]*\)".*"email"\s*:\s*"\([^"]*\)"/\1|\2/' | grep '|')
            
            [[ $(echo "$resp" | grep -c '"sha"') -lt 100 ]] && break
        done
        echo "Mapped ${#email_to_github[@]} emails"
    fi
fi

echo "Sources: $SOURCES"

try_source() {
    local src=$1 name=$2 email=$3 out=$4
    
    case "$src" in
        api)
            [[ -n "${email_to_github[$email]}" ]] || return 1
            curl -sfL -o "$out" "https://github.com/${email_to_github[$email]}.png?size=${SIZE}"
            ;;
        noreply)
            [[ "$email" =~ ^([0-9]+\+)?([^@]+)@users\.noreply\.github\.com$ ]] || return 1
            curl -sfL -o "$out" "https://github.com/${BASH_REMATCH[2]}.png?size=${SIZE}"
            ;;
        name)
            curl -sfL -o "$out" "https://github.com/${name}.png?size=${SIZE}"
            ;;
        gravatar)
            [[ "$email" == *"@users.noreply.github.com" ]] && return 1
            local hash=$(echo -n "$email" | tr '[:upper:]' '[:lower:]' | md5sum | cut -d' ' -f1)
            curl -sf -o "$out" "https://www.gravatar.com/avatar/${hash}?s=${SIZE}&d=404"
            ;;
        *) return 1 ;;
    esac
}

declare -A seen
declare -A name_cnt

git log --format='%aN|%aE' | sort -u | while IFS='|' read -r name email; do
    [[ -z "$name" ]] && continue
    
    key="${name}|${email}"
    [[ -n "${seen[$key]}" ]] && continue
    seen[$key]=1
    
    # Handle duplicate names
    suffix=""
    if [[ -n "${name_cnt[$name]}" ]]; then
        [[ "$SAVE_DUPES" != true ]] && continue
        name_cnt[$name]=$((name_cnt[$name] + 1))
        suffix="_${name_cnt[$name]}"
    else
        name_cnt[$name]=1
    fi
    
    out="$OUTPUT_DIR/${name}${suffix}.png"
    [[ -f "$out" ]] && continue
    
    IFS=',' read -ra srcs <<< "$SOURCES"
    
    if [[ "$SAVE_ALL" == true ]]; then
        echo "$name <$email>"
        for src in "${srcs[@]}"; do
            mkdir -p "$OUTPUT_DIR/$src"
            src_out="$OUTPUT_DIR/$src/${name}${suffix}.png"
            [[ -f "$src_out" ]] && continue
            try_source "$src" "$name" "$email" "$src_out" && echo "  $src: ok"
        done
    else
        found=false
        for src in "${srcs[@]}"; do
            if try_source "$src" "$name" "$email" "$out"; then
                echo "$name${suffix:+ ($suffix)} ($src)"
                found=true
                break
            fi
        done
        [[ "$found" == false ]] && echo "$name${suffix:+ ($suffix)} -"
    fi
    sleep 0.2
done

echo "Done: $OUTPUT_DIR"
echo "Usage: gource --user-image-dir \"$OUTPUT_DIR\""
