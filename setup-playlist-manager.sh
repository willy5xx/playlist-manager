#!/usr/bin/env bash
# ============================================================================
# Playlist Manager - Plug & Play Setup Script
# ============================================================================
#
# This script sets up the Playlist Manager web app on a SmartSelect kiosk NUC.
# It allows you to manage the kiosk screen content (add/remove/reorder videos
# and images) from any browser on the same network.
#
# PREREQUISITES:
#   - Ubuntu 20.04+ (SmartSelect NUC)
#   - Python 3 with pip
#   - SmartSelect app already installed at /home/vs/smartselect
#   - Run as the 'vs' user (or a user with write access to the smartselect DB)
#
# USAGE:
#   chmod +x setup-playlist-manager.sh
#   ./setup-playlist-manager.sh
#
# After setup, access the Playlist Manager at:
#   http://<machine-ip>:5555
#
# ============================================================================

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

echo -e "${BLUE}============================================${NC}"
echo -e "${BLUE}  Playlist Manager - Setup Script${NC}"
echo -e "${BLUE}============================================${NC}"
echo ""

# --- Configuration ---
INSTALL_DIR="/home/vs/playlist-manager"
SMARTSELECT_DIR="/home/vs/smartselect"
DB_PATH="${SMARTSELECT_DIR}/db/smartselect.sqlite"
VIDEO_DIR="${SMARTSELECT_DIR}/public/media/signage_videos"
PORT=5555

# --- Preflight checks ---
echo -e "${YELLOW}[1/6] Running preflight checks...${NC}"

if [ ! -d "$SMARTSELECT_DIR" ]; then
    echo -e "${RED}ERROR: SmartSelect not found at ${SMARTSELECT_DIR}${NC}"
    echo "       Make sure the SmartSelect app is installed first."
    exit 1
fi

if [ ! -f "$DB_PATH" ]; then
    echo -e "${RED}ERROR: Database not found at ${DB_PATH}${NC}"
    exit 1
fi

if [ ! -d "$VIDEO_DIR" ]; then
    echo -e "${YELLOW}WARNING: Video directory not found. Creating ${VIDEO_DIR}${NC}"
    mkdir -p "$VIDEO_DIR"
fi

if ! command -v python3 &> /dev/null; then
    echo -e "${RED}ERROR: python3 is not installed${NC}"
    exit 1
fi

if ! python3 -c "import pip" &> /dev/null; then
    echo -e "${RED}ERROR: pip is not installed. Run: sudo apt install python3-pip${NC}"
    exit 1
fi

echo -e "${GREEN}  ✓ All preflight checks passed${NC}"

# --- Create directory structure ---
echo -e "${YELLOW}[2/6] Creating directory structure...${NC}"
mkdir -p "${INSTALL_DIR}/templates"
echo -e "${GREEN}  ✓ Directories created${NC}"

# --- Write requirements.txt ---
echo -e "${YELLOW}[3/6] Installing dependencies...${NC}"
cat > "${INSTALL_DIR}/requirements.txt" << 'REQUIREMENTS_EOF'
flask==3.0.0
REQUIREMENTS_EOF

pip3 install --user -q -r "${INSTALL_DIR}/requirements.txt" 2>/dev/null || \
    pip3 install -q -r "${INSTALL_DIR}/requirements.txt" 2>/dev/null || \
    pip install -q -r "${INSTALL_DIR}/requirements.txt"
echo -e "${GREEN}  ✓ Dependencies installed${NC}"

# --- Write app.py ---
echo -e "${YELLOW}[4/6] Writing application files...${NC}"

cat > "${INSTALL_DIR}/app.py" << 'APP_EOF'
#!/usr/bin/env python3
"""
Playlist Manager - Standalone web app for managing kiosk playlist content.
Accessible from any dev machine on the network.
"""

import os
import sqlite3
import uuid
import urllib.request
from flask import Flask, render_template, request, jsonify, send_from_directory
from werkzeug.utils import secure_filename

app = Flask(__name__)

# Constants
DB_PATH = "/home/vs/smartselect/db/smartselect.sqlite"
VIDEO_DIR = "/home/vs/smartselect/public/media/signage_videos"
PLAYLIST_ID = "32d242f4-d0de-41e8-9d36-e7fa651bcde8"
KIOSK_API_URL = "http://localhost:3000/api/caching/rewarm"

# Allowed file extensions
ALLOWED_EXTENSIONS = {'.mp4', '.jpg', '.jpeg', '.png', '.webp'}


def get_db_connection():
    """Get SQLite database connection."""
    return sqlite3.connect(DB_PATH)


def refresh_kiosk_cache():
    """Trigger kiosk playlist cache refresh."""
    try:
        req = urllib.request.Request(
            KIOSK_API_URL,
            headers={"Cache-Control": "no-cache"}
        )
        urllib.request.urlopen(req, timeout=5)
        return True
    except Exception as e:
        print(f"Warning: Could not refresh cache: {e}")
        return False


@app.route('/')
def index():
    """Serve the main UI."""
    return render_template('index.html')


@app.route('/api/playlist', methods=['GET'])
def get_playlist():
    """Get current playlist items."""
    try:
        conn = get_db_connection()
        cur = conn.cursor()

        cur.execute('''
            SELECT
                m.id,
                m.mediaIdentifier,
                m.type,
                pi."order",
                pi.duration,
                pi.id as playlistItemId
            FROM playlistItems pi
            JOIN media m ON pi.mediaId = m.id
            WHERE pi.playlistId = ?
            ORDER BY pi."order"
        ''', (PLAYLIST_ID,))

        items = []
        for row in cur.fetchall():
            media_id, media_identifier, media_type, order, duration, playlist_item_id = row
            filename = os.path.basename(media_identifier)
            items.append({
                'id': media_id,
                'playlistItemId': playlist_item_id,
                'filename': filename,
                'mediaIdentifier': media_identifier,
                'type': media_type,
                'order': order,
                'duration': duration,
                'durationSeconds': duration / 1000 if duration else 0
            })

        conn.close()
        return jsonify({'items': items})
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/playlist/add', methods=['POST'])
def add_to_playlist():
    """Add a new media file to the playlist."""
    try:
        if 'file' not in request.files:
            return jsonify({'error': 'No file provided'}), 400

        file = request.files['file']
        if file.filename == '':
            return jsonify({'error': 'No file selected'}), 400

        try:
            duration_seconds = int(request.form.get('duration', 10))
        except (ValueError, TypeError):
            duration_seconds = 10

        duration_ms = duration_seconds * 1000

        filename = secure_filename(file.filename)
        ext = os.path.splitext(filename)[1].lower()
        if ext not in ALLOWED_EXTENSIONS:
            return jsonify({'error': f'File type not allowed. Allowed: {", ".join(ALLOWED_EXTENSIONS)}'}), 400

        if ext == '.mp4':
            media_type = 'VIDEO'
        else:
            media_type = 'IMAGE'

        filepath = os.path.join(VIDEO_DIR, filename)

        if os.path.exists(filepath):
            return jsonify({'error': f'File {filename} already exists'}), 400

        file.save(filepath)

        conn = get_db_connection()
        cur = conn.cursor()

        full_path = f"signage_videos/{filename}"

        cur.execute('SELECT id FROM media WHERE mediaIdentifier = ?', (full_path,))
        row = cur.fetchone()

        if row:
            media_id = row[0]
        else:
            media_id = str(uuid.uuid4())
            cur.execute('''
                INSERT INTO media (id, mediaIdentifier, mediaFormat, type, category, isActive, createdAt, updatedAt)
                VALUES (?, ?, 'LARGE', ?, 'SIGNAGE', 1, datetime('now'), datetime('now'))
            ''', (media_id, full_path, media_type))

        cur.execute('SELECT id FROM playlistItems WHERE mediaId = ? AND playlistId = ?', (media_id, PLAYLIST_ID))
        if cur.fetchone():
            conn.close()
            return jsonify({'error': 'Media already in playlist'}), 400

        cur.execute('SELECT MAX("order") FROM playlistItems WHERE playlistId = ?', (PLAYLIST_ID,))
        max_order = cur.fetchone()[0]
        next_order = (max_order or -1) + 1

        item_id = str(uuid.uuid4())
        cur.execute('''
            INSERT INTO playlistItems (id, duration, "order", playlistId, mediaId, createdAt, updatedAt)
            VALUES (?, ?, ?, ?, ?, datetime('now'), datetime('now'))
        ''', (item_id, duration_ms, next_order, PLAYLIST_ID, media_id))

        conn.commit()
        conn.close()

        refresh_kiosk_cache()

        return jsonify({
            'success': True,
            'message': f'Added {filename} to playlist',
            'mediaId': media_id,
            'order': next_order
        })
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/playlist/<media_identifier>', methods=['DELETE'])
def remove_from_playlist(media_identifier):
    """Remove a media item from the playlist."""
    try:
        conn = get_db_connection()
        cur = conn.cursor()

        full_path = f"signage_videos/{media_identifier}"

        cur.execute('SELECT id FROM media WHERE mediaIdentifier = ?', (full_path,))
        row = cur.fetchone()

        if not row:
            conn.close()
            return jsonify({'error': 'Media not found'}), 404

        media_id = row[0]

        cur.execute('DELETE FROM playlistItems WHERE mediaId = ? AND playlistId = ?', (media_id, PLAYLIST_ID))

        if cur.rowcount == 0:
            conn.close()
            return jsonify({'error': 'Media not in playlist'}), 404

        conn.commit()
        conn.close()

        refresh_kiosk_cache()

        return jsonify({
            'success': True,
            'message': f'Removed {media_identifier} from playlist'
        })
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/playlist/reorder', methods=['PUT'])
def reorder_playlist():
    """Reorder playlist items."""
    try:
        data = request.get_json()
        if not data or 'items' not in data:
            return jsonify({'error': 'Invalid request data'}), 400

        items = data['items']

        conn = get_db_connection()
        cur = conn.cursor()

        for item in items:
            playlist_item_id = item.get('playlistItemId')
            new_order = item.get('order')

            if playlist_item_id is None or new_order is None:
                continue

            cur.execute('''
                UPDATE playlistItems
                SET "order" = ?, updatedAt = datetime('now')
                WHERE id = ? AND playlistId = ?
            ''', (new_order, playlist_item_id, PLAYLIST_ID))

        conn.commit()
        conn.close()

        refresh_kiosk_cache()

        return jsonify({
            'success': True,
            'message': 'Playlist reordered'
        })
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/available-files', methods=['GET'])
def get_available_files():
    """List files on disk that are NOT currently in the playlist."""
    try:
        all_files = set()
        for f in os.listdir(VIDEO_DIR):
            ext = os.path.splitext(f)[1].lower()
            if ext in ALLOWED_EXTENSIONS:
                all_files.add(f)

        conn = get_db_connection()
        cur = conn.cursor()
        cur.execute('''
            SELECT m.mediaIdentifier
            FROM playlistItems pi
            JOIN media m ON pi.mediaId = m.id
            WHERE pi.playlistId = ?
        ''', (PLAYLIST_ID,))
        in_playlist = {os.path.basename(row[0]) for row in cur.fetchall()}
        conn.close()

        available = sorted(all_files - in_playlist)
        items = []
        for filename in available:
            ext = os.path.splitext(filename)[1].lower()
            media_type = 'VIDEO' if ext == '.mp4' else 'IMAGE'
            items.append({
                'filename': filename,
                'type': media_type
            })

        return jsonify({'items': items})
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/playlist/add-existing', methods=['POST'])
def add_existing_to_playlist():
    """Add an existing file (already on disk) to the playlist."""
    try:
        data = request.get_json()
        if not data or 'filename' not in data:
            return jsonify({'error': 'No filename provided'}), 400

        filename = data['filename']
        duration_seconds = data.get('duration', 10)
        duration_ms = int(duration_seconds) * 1000

        filepath = os.path.join(VIDEO_DIR, filename)
        if not os.path.exists(filepath):
            return jsonify({'error': f'File {filename} not found on disk'}), 404

        ext = os.path.splitext(filename)[1].lower()
        if ext not in ALLOWED_EXTENSIONS:
            return jsonify({'error': 'File type not allowed'}), 400

        media_type = 'VIDEO' if ext == '.mp4' else 'IMAGE'
        full_path = f"signage_videos/{filename}"

        conn = get_db_connection()
        cur = conn.cursor()

        cur.execute('SELECT id FROM media WHERE mediaIdentifier = ?', (full_path,))
        row = cur.fetchone()

        if row:
            media_id = row[0]
        else:
            media_id = str(uuid.uuid4())
            cur.execute('''
                INSERT INTO media (id, mediaIdentifier, mediaFormat, type, category, isActive, createdAt, updatedAt)
                VALUES (?, ?, 'LARGE', ?, 'SIGNAGE', 1, datetime('now'), datetime('now'))
            ''', (media_id, full_path, media_type))

        cur.execute('SELECT id FROM playlistItems WHERE mediaId = ? AND playlistId = ?', (media_id, PLAYLIST_ID))
        if cur.fetchone():
            conn.close()
            return jsonify({'error': 'Media already in playlist'}), 400

        cur.execute('SELECT MAX("order") FROM playlistItems WHERE playlistId = ?', (PLAYLIST_ID,))
        max_order = cur.fetchone()[0]
        next_order = (max_order or -1) + 1

        item_id = str(uuid.uuid4())
        cur.execute('''
            INSERT INTO playlistItems (id, duration, "order", playlistId, mediaId, createdAt, updatedAt)
            VALUES (?, ?, ?, ?, ?, datetime('now'), datetime('now'))
        ''', (item_id, duration_ms, next_order, PLAYLIST_ID, media_id))

        conn.commit()
        conn.close()

        refresh_kiosk_cache()

        return jsonify({
            'success': True,
            'message': f'Added {filename} to playlist',
            'mediaId': media_id,
            'order': next_order
        })
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/media/<path:filename>')
def serve_media(filename):
    """Serve media files for preview."""
    return send_from_directory(VIDEO_DIR, filename)


@app.route('/api/health', methods=['GET'])
def health_check():
    """Health check endpoint."""
    db_writable = os.access(DB_PATH, os.W_OK)
    media_dir_writable = os.access(VIDEO_DIR, os.W_OK)

    return jsonify({
        'status': 'ok',
        'db_path': DB_PATH,
        'db_writable': db_writable,
        'media_dir': VIDEO_DIR,
        'media_dir_writable': media_dir_writable
    })


if __name__ == '__main__':
    if not os.access(DB_PATH, os.W_OK):
        print(f"WARNING: Database file {DB_PATH} is not writable!")
        print("Run as 'vs' user or fix permissions: chmod 664 {DB_PATH}")

    if not os.access(VIDEO_DIR, os.W_OK):
        print(f"WARNING: Media directory {VIDEO_DIR} is not writable!")

    app.run(host='0.0.0.0', port=5555, debug=True)
APP_EOF

# --- Write index.html ---
cat > "${INSTALL_DIR}/templates/index.html" << 'HTML_EOF'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Playlist Manager</title>
    <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body {
            font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Oxygen, Ubuntu, Cantarell, sans-serif;
            background: #1a1a1a; color: #e0e0e0; padding: 20px; line-height: 1.6;
        }
        .container { max-width: 1200px; margin: 0 auto; }
        h1 { margin-bottom: 30px; color: #fff; font-size: 28px; font-weight: 600; }
        .status-bar {
            background: #2a2a2a; padding: 12px 16px; border-radius: 6px;
            margin-bottom: 20px; min-height: 48px; display: flex; align-items: center;
        }
        .status-bar.success { background: #1e4620; color: #4caf50; }
        .status-bar.error { background: #4a1e1e; color: #f44336; }
        .upload-section, .available-section, .playlist-section {
            background: #2a2a2a; padding: 24px; border-radius: 8px; margin-bottom: 30px;
        }
        .upload-section h2, .available-section h2, .playlist-section h2 {
            font-size: 18px; margin-bottom: 16px; color: #fff;
        }
        .upload-form { display: flex; gap: 12px; align-items: flex-end; flex-wrap: wrap; }
        .form-group { display: flex; flex-direction: column; gap: 6px; }
        .form-group label { font-size: 13px; color: #aaa; }
        input[type="file"] {
            padding: 8px 12px; background: #1a1a1a; border: 1px solid #444;
            border-radius: 4px; color: #e0e0e0; cursor: pointer;
        }
        input[type="number"] {
            padding: 8px 12px; background: #1a1a1a; border: 1px solid #444;
            border-radius: 4px; color: #e0e0e0; width: 120px;
        }
        button {
            padding: 8px 20px; background: #4a90e2; color: white; border: none;
            border-radius: 4px; cursor: pointer; font-size: 14px; font-weight: 500;
            transition: background 0.2s;
        }
        button:hover { background: #357abd; }
        button:disabled { background: #555; cursor: not-allowed; }
        button.btn-danger { background: #e74c3c; padding: 6px 12px; font-size: 13px; }
        button.btn-danger:hover { background: #c0392b; }
        button.btn-success { background: #27ae60; padding: 6px 12px; font-size: 13px; }
        button.btn-success:hover { background: #219a52; }
        table { width: 100%; border-collapse: collapse; }
        thead { background: #1a1a1a; }
        th {
            padding: 12px; text-align: left; font-weight: 600;
            font-size: 13px; color: #aaa; text-transform: uppercase;
        }
        tbody tr {
            border-bottom: 1px solid #333; cursor: move; transition: background 0.2s;
        }
        tbody tr:hover { background: #333; }
        tbody tr.dragging { opacity: 0.5; }
        tbody tr.drag-over { border-top: 2px solid #4a90e2; }
        td { padding: 12px; font-size: 14px; }
        .preview {
            width: 60px; height: 60px; object-fit: cover;
            border-radius: 4px; background: #1a1a1a;
        }
        .type-badge {
            display: inline-block; padding: 4px 8px; border-radius: 4px;
            font-size: 12px; font-weight: 600;
        }
        .type-badge.video { background: #3498db; color: white; }
        .type-badge.image { background: #9b59b6; color: white; }
        .drag-handle { color: #666; cursor: grab; font-size: 18px; user-select: none; }
        .drag-handle:active { cursor: grabbing; }
        .available-header {
            display: flex; justify-content: space-between; align-items: center; margin-bottom: 16px;
        }
        .available-header h2 { margin-bottom: 0; }
        .available-grid {
            display: grid; grid-template-columns: repeat(auto-fill, minmax(250px, 1fr)); gap: 12px;
        }
        .available-card {
            background: #1a1a1a; border: 1px solid #333; border-radius: 6px;
            padding: 12px; display: flex; align-items: center; gap: 12px;
        }
        .available-card .preview {
            width: 50px; height: 50px; object-fit: cover; border-radius: 4px; flex-shrink: 0;
        }
        .available-card-info { flex: 1; min-width: 0; }
        .available-card-info .filename { font-size: 12px; color: #ccc; word-break: break-all; }
        .available-card-info .type { margin-top: 4px; }
        .empty-state { text-align: center; padding: 60px 20px; color: #666; }
        .empty-state svg { width: 64px; height: 64px; margin-bottom: 16px; opacity: 0.3; }
        .loading { text-align: center; padding: 40px; color: #666; }
    </style>
</head>
<body>
    <div class="container">
        <h1>🎬 Playlist Manager</h1>
        <div id="statusBar" class="status-bar">Ready</div>

        <div class="upload-section">
            <h2>Add Media</h2>
            <form id="uploadForm" class="upload-form">
                <div class="form-group">
                    <label for="fileInput">Select File</label>
                    <input type="file" id="fileInput" accept=".mp4,.jpg,.jpeg,.png,.webp" required>
                </div>
                <div class="form-group">
                    <label for="durationInput">Duration (seconds)</label>
                    <input type="number" id="durationInput" min="1" max="300" value="10" required>
                </div>
                <button type="submit" id="uploadBtn">Add to Playlist</button>
            </form>
        </div>

        <div id="availableSection" class="available-section" style="display: none;">
            <div class="available-header">
                <h2>Available Files (not in playlist)</h2>
                <button id="addAllBtn" class="btn-success" onclick="addAllAvailable()">Add All to Playlist</button>
            </div>
            <div id="availableContainer"></div>
        </div>

        <div class="playlist-section">
            <h2>Current Playlist</h2>
            <div id="playlistContainer">
                <div class="loading">Loading playlist...</div>
            </div>
        </div>
    </div>

    <script>
        let playlist = [];
        let draggedItem = null;

        document.addEventListener('DOMContentLoaded', () => {
            loadPlaylist();
            loadAvailableFiles();
        });

        document.getElementById('uploadForm').addEventListener('submit', async (e) => {
            e.preventDefault();
            const fileInput = document.getElementById('fileInput');
            const durationInput = document.getElementById('durationInput');
            const uploadBtn = document.getElementById('uploadBtn');
            if (!fileInput.files.length) { showStatus('Please select a file', 'error'); return; }
            const formData = new FormData();
            formData.append('file', fileInput.files[0]);
            formData.append('duration', durationInput.value);
            uploadBtn.disabled = true;
            showStatus('Uploading...', '');
            try {
                const response = await fetch('/api/playlist/add', { method: 'POST', body: formData });
                const data = await response.json();
                if (response.ok) {
                    showStatus(data.message || 'Successfully added to playlist', 'success');
                    fileInput.value = ''; durationInput.value = '10';
                    loadPlaylist(); loadAvailableFiles();
                } else { showStatus(data.error || 'Failed to add media', 'error'); }
            } catch (error) { showStatus('Error: ' + error.message, 'error'); }
            finally { uploadBtn.disabled = false; }
        });

        async function loadPlaylist() {
            try {
                const response = await fetch('/api/playlist');
                const data = await response.json();
                if (response.ok) { playlist = data.items; renderPlaylist(); }
                else { showStatus('Error loading playlist: ' + (data.error || 'Unknown error'), 'error'); }
            } catch (error) { showStatus('Error: ' + error.message, 'error'); }
        }

        function renderPlaylist() {
            const container = document.getElementById('playlistContainer');
            if (playlist.length === 0) {
                container.innerHTML = '<div class="empty-state"><p>No items in playlist</p><p style="font-size:13px;margin-top:8px;">Upload a video or image to get started</p></div>';
                return;
            }
            container.innerHTML = `
                <table><thead><tr>
                    <th style="width:40px;"></th><th style="width:60px;">Order</th>
                    <th style="width:80px;">Preview</th><th>Filename</th>
                    <th style="width:100px;">Type</th><th style="width:120px;">Duration</th>
                    <th style="width:100px;">Actions</th>
                </tr></thead>
                <tbody id="playlistBody">
                    ${playlist.map((item, index) => `
                        <tr draggable="true" data-playlist-item-id="${item.playlistItemId}" data-index="${index}">
                            <td><span class="drag-handle">☰</span></td>
                            <td>${item.order + 1}</td>
                            <td>${item.type === 'VIDEO'
                                ? `<video class="preview" src="/media/${item.filename}" muted></video>`
                                : `<img class="preview" src="/media/${item.filename}" alt="${item.filename}">`}</td>
                            <td>${item.filename}</td>
                            <td><span class="type-badge ${item.type.toLowerCase()}">${item.type}</span></td>
                            <td>${item.durationSeconds}s</td>
                            <td><button class="btn-danger" onclick="removeItem('${item.filename}')">Remove</button></td>
                        </tr>`).join('')}
                </tbody></table>`;
            addDragAndDropListeners();
        }

        function addDragAndDropListeners() {
            document.querySelectorAll('#playlistBody tr').forEach(row => {
                row.addEventListener('dragstart', handleDragStart);
                row.addEventListener('dragover', handleDragOver);
                row.addEventListener('drop', handleDrop);
                row.addEventListener('dragend', handleDragEnd);
                row.addEventListener('dragenter', handleDragEnter);
                row.addEventListener('dragleave', handleDragLeave);
            });
        }
        function handleDragStart(e) { draggedItem = this; this.classList.add('dragging'); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/html', this.innerHTML); }
        function handleDragOver(e) { e.preventDefault(); e.dataTransfer.dropEffect = 'move'; return false; }
        function handleDragEnter(e) { if (this !== draggedItem) this.classList.add('drag-over'); }
        function handleDragLeave(e) { this.classList.remove('drag-over'); }
        function handleDrop(e) {
            e.stopPropagation();
            if (draggedItem !== this) {
                const draggedIndex = parseInt(draggedItem.dataset.index);
                const targetIndex = parseInt(this.dataset.index);
                const item = playlist.splice(draggedIndex, 1)[0];
                playlist.splice(targetIndex, 0, item);
                savePlaylistOrder();
            }
            return false;
        }
        function handleDragEnd(e) { this.classList.remove('dragging'); document.querySelectorAll('#playlistBody tr').forEach(r => r.classList.remove('drag-over')); }

        async function savePlaylistOrder() {
            const items = playlist.map((item, index) => ({ playlistItemId: item.playlistItemId, order: index }));
            try {
                const response = await fetch('/api/playlist/reorder', { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ items }) });
                const data = await response.json();
                if (response.ok) { showStatus('Playlist reordered', 'success'); }
                else { showStatus('Error reordering: ' + (data.error || 'Unknown error'), 'error'); }
                loadPlaylist();
            } catch (error) { showStatus('Error: ' + error.message, 'error'); loadPlaylist(); }
        }

        async function removeItem(filename) {
            if (!confirm(`Remove "${filename}" from playlist?`)) return;
            try {
                const response = await fetch(`/api/playlist/${filename}`, { method: 'DELETE' });
                const data = await response.json();
                if (response.ok) { showStatus(data.message || 'Removed', 'success'); loadPlaylist(); loadAvailableFiles(); }
                else { showStatus(data.error || 'Failed to remove', 'error'); }
            } catch (error) { showStatus('Error: ' + error.message, 'error'); }
        }

        async function loadAvailableFiles() {
            try {
                const response = await fetch('/api/available-files');
                const data = await response.json();
                const section = document.getElementById('availableSection');
                const container = document.getElementById('availableContainer');
                if (response.ok && data.items.length > 0) {
                    section.style.display = 'block';
                    container.innerHTML = `<div class="available-grid">${data.items.map(item => `
                        <div class="available-card">
                            ${item.type === 'VIDEO' ? `<video class="preview" src="/media/${item.filename}" muted></video>` : `<img class="preview" src="/media/${item.filename}" alt="${item.filename}">`}
                            <div class="available-card-info">
                                <div class="filename">${item.filename}</div>
                                <div class="type"><span class="type-badge ${item.type.toLowerCase()}">${item.type}</span></div>
                            </div>
                            <button class="btn-success" onclick="addExisting('${item.filename}')">Add</button>
                        </div>`).join('')}</div>`;
                } else { section.style.display = 'none'; }
            } catch (error) { console.error('Error loading available files:', error); }
        }

        async function addExisting(filename) {
            showStatus(`Adding ${filename}...`, '');
            try {
                const response = await fetch('/api/playlist/add-existing', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ filename, duration: 10 }) });
                const data = await response.json();
                if (response.ok) { showStatus(data.message || 'Added', 'success'); loadPlaylist(); loadAvailableFiles(); }
                else { showStatus(data.error || 'Failed to add', 'error'); }
            } catch (error) { showStatus('Error: ' + error.message, 'error'); }
        }

        async function addAllAvailable() {
            const btn = document.getElementById('addAllBtn');
            btn.disabled = true;
            showStatus('Adding all files to playlist...', '');
            try {
                const response = await fetch('/api/available-files');
                const data = await response.json();
                if (!response.ok || !data.items.length) { showStatus('No available files', 'error'); btn.disabled = false; return; }
                let added = 0, errors = 0;
                for (const item of data.items) {
                    try {
                        const res = await fetch('/api/playlist/add-existing', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ filename: item.filename, duration: 10 }) });
                        if (res.ok) added++; else errors++;
                    } catch { errors++; }
                }
                showStatus(`Added ${added} file(s)` + (errors ? `, ${errors} failed` : ''), errors ? 'error' : 'success');
                loadPlaylist(); loadAvailableFiles();
            } catch (error) { showStatus('Error: ' + error.message, 'error'); }
            finally { btn.disabled = false; }
        }

        function showStatus(message, type) {
            const s = document.getElementById('statusBar');
            s.textContent = message; s.className = 'status-bar';
            if (type) s.classList.add(type);
        }
    </script>
</body>
</html>
HTML_EOF

echo -e "${GREEN}  ✓ Application files written${NC}"

# --- Set up systemd user service ---
echo -e "${YELLOW}[5/6] Setting up systemd service (auto-start on boot)...${NC}"

mkdir -p ~/.config/systemd/user

cat > ~/.config/systemd/user/playlist-manager.service << SERVICE_EOF
[Unit]
Description=Playlist Manager Web App
After=network.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}
ExecStart=/usr/bin/python3 ${INSTALL_DIR}/app.py
Restart=always
RestartSec=5
Environment=PYTHONUNBUFFERED=1

[Install]
WantedBy=default.target
SERVICE_EOF

systemctl --user daemon-reload
systemctl --user enable playlist-manager.service
systemctl --user restart playlist-manager.service

# Enable lingering so user services start at boot (even without login)
loginctl enable-linger "$(whoami)" 2>/dev/null || true

echo -e "${GREEN}  ✓ Systemd service installed and started${NC}"

# --- Print summary ---
echo -e "${YELLOW}[6/6] Getting network info...${NC}"

INTERNAL_IP=$(hostname -I | awk '{print $1}')

echo ""
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}  Setup Complete!${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""
echo -e "  Playlist Manager is now running and will auto-start on boot."
echo ""
echo -e "  ${BLUE}Access URL:${NC}  http://${INTERNAL_IP}:${PORT}"
echo ""
echo -e "  ${BLUE}Manage the service:${NC}"
echo -e "    Start:   systemctl --user start playlist-manager"
echo -e "    Stop:    systemctl --user stop playlist-manager"
echo -e "    Restart: systemctl --user restart playlist-manager"
echo -e "    Status:  systemctl --user status playlist-manager"
echo -e "    Logs:    journalctl --user -u playlist-manager -f"
echo ""
echo -e "  ${BLUE}How it works:${NC}"
echo -e "    - Open the URL above from any browser on the same network"
echo -e "    - Upload new videos/images or add existing files from disk"
echo -e "    - Drag and drop to reorder, click Remove to delete"
echo -e "    - Changes auto-propagate to the kiosk after its current slide loop"
echo ""
echo -e "  ${BLUE}Files installed to:${NC} ${INSTALL_DIR}"
echo -e "  ${BLUE}Kiosk DB:${NC}           ${DB_PATH}"
echo -e "  ${BLUE}Media directory:${NC}    ${VIDEO_DIR}"
echo ""

# Quick health check
sleep 2
if curl -s "http://localhost:${PORT}/api/health" | python3 -c "import sys,json; d=json.load(sys.stdin); print('  Health: ✓ OK' if d.get('status')=='ok' else '  Health: ✗ Issue detected')" 2>/dev/null; then
    echo ""
else
    echo -e "  ${YELLOW}Note: Service may still be starting. Check: systemctl --user status playlist-manager${NC}"
fi
