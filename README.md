# Playlist Manager

Standalone web app for managing kiosk playlist content (videos and images).

## Quick Start

```bash
# Start the app
cd /home/vs/playlist-manager
python3 app.py
```

The app will be available at:
- Local: http://localhost:5555
- LAN: http://10.1.10.202:5555
- External: via NUC's public IP (if port 5555 is forwarded)

## Features

- **Upload media**: Add videos (.mp4) or images (.jpg, .png, .webp) to the playlist
- **Set duration**: Specify how long images should display (videos play to completion)
- **Drag to reorder**: Rearrange playlist items by dragging rows
- **Remove items**: Delete items from the playlist
- **Auto-refresh**: Kiosk display updates automatically after changes

## API Endpoints

- `GET /` - Web UI
- `GET /api/health` - Health check and permissions status
- `GET /api/playlist` - List current playlist items
- `POST /api/playlist/add` - Upload and add media (multipart form: file, duration)
- `DELETE /api/playlist/<filename>` - Remove media from playlist
- `PUT /api/playlist/reorder` - Update playlist order
- `GET /media/<filename>` - Serve media file for preview

## Architecture

```
Dev Browser → http://10.1.10.202:5555 → Flask App (port 5555)
                                            ↓
                                     SQLite Database
                                     (/home/vs/smartselect/db/smartselect.sqlite)
                                            ↓
                                     Kiosk Node App (port 3000)
                                            ↓
                                     Chromium Kiosk Display
```

## Files

- `app.py` - Flask backend with all API endpoints
- `templates/index.html` - Single-page web UI
- `requirements.txt` - Python dependencies (flask==3.0.0)

## Database

Operates on the same SQLite database as the kiosk app:
- Database: `/home/vs/smartselect/db/smartselect.sqlite`
- Media files: `/home/vs/smartselect/public/media/signage_videos/`
- Playlist ID: `32d242f4-d0de-41e8-9d36-e7fa651bcde8`

## Permissions

The database file is set to 664 (group-writable) so both the kiosk app and playlist manager can write to it.

## Running as a Service (Optional)

To auto-start on boot, create a systemd user service:

```bash
cat > ~/.config/systemd/user/playlist-manager.service <<'EOF'
[Unit]
Description=Playlist Manager Web App

[Service]
Type=simple
WorkingDirectory=/home/vs/playlist-manager
ExecStart=/usr/bin/python3 /home/vs/playlist-manager/app.py
Restart=always

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable playlist-manager.service
systemctl --user start playlist-manager.service
```
