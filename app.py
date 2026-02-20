#!/usr/bin/env python3
"""
Dev Control Panel - Standalone web app for managing kiosk configuration.
Accessible from any dev machine on the network.

Features:
- Playlist management (videos/images)
- Machine features configuration
- Product pricing
- Stock management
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
THUMBNAILS_DIR = "/home/vs/smartselect/public/media/thumbnails"
PLAYLIST_ID = "32d242f4-d0de-41e8-9d36-e7fa651bcde8"
VENDING_MACHINE_ID = "cd0dea63-8c24-4e61-b43a-03ae7c1cbc6d"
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


@app.route('/favicon.ico')
def favicon():
    return '', 204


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
        
        # Get videos in playlist with their order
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
                'durationSeconds': duration if duration else 0
            })
        
        conn.close()
        return jsonify({'items': items})
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/playlist/add', methods=['POST'])
def add_to_playlist():
    """Add a new media file to the playlist."""
    try:
        # Check if file is present
        if 'file' not in request.files:
            return jsonify({'error': 'No file provided'}), 400
        
        file = request.files['file']
        if file.filename == '':
            return jsonify({'error': 'No file selected'}), 400
        
        # Get duration (in seconds) - DB stores seconds
        try:
            duration_seconds = int(request.form.get('duration', 10))
        except (ValueError, TypeError):
            duration_seconds = 10
        
        # Validate file extension
        filename = secure_filename(file.filename)
        ext = os.path.splitext(filename)[1].lower()
        if ext not in ALLOWED_EXTENSIONS:
            return jsonify({'error': f'File type not allowed. Allowed: {", ".join(ALLOWED_EXTENSIONS)}'}), 400
        
        # Determine media type
        if ext == '.mp4':
            media_type = 'VIDEO'
        else:
            media_type = 'IMAGE'
        
        # Save file
        filepath = os.path.join(VIDEO_DIR, filename)
        
        # Check if file already exists
        if os.path.exists(filepath):
            return jsonify({'error': f'File {filename} already exists'}), 400
        
        file.save(filepath)
        
        # Add to database
        conn = get_db_connection()
        cur = conn.cursor()
        
        full_path = f"signage_videos/{filename}"
        
        # Check if media already exists in DB
        cur.execute('SELECT id FROM media WHERE mediaIdentifier = ?', (full_path,))
        row = cur.fetchone()
        
        if row:
            media_id = row[0]
        else:
            # Add to media table
            media_id = str(uuid.uuid4())
            cur.execute('''
                INSERT INTO media (id, mediaIdentifier, mediaFormat, type, category, isActive, createdAt, updatedAt)
                VALUES (?, ?, 'LARGE', ?, 'SIGNAGE', 1, datetime('now'), datetime('now'))
            ''', (media_id, full_path, media_type))
        
        # Check if already in playlist
        cur.execute('SELECT id FROM playlistItems WHERE mediaId = ? AND playlistId = ?', (media_id, PLAYLIST_ID))
        if cur.fetchone():
            conn.close()
            return jsonify({'error': 'Media already in playlist'}), 400
        
        # Get next order number
        cur.execute('SELECT MAX("order") FROM playlistItems WHERE playlistId = ?', (PLAYLIST_ID,))
        max_order = cur.fetchone()[0]
        next_order = (max_order or -1) + 1
        
        # Add to playlist
        item_id = str(uuid.uuid4())
        cur.execute('''
            INSERT INTO playlistItems (id, duration, "order", playlistId, mediaId, createdAt, updatedAt)
            VALUES (?, ?, ?, ?, ?, datetime('now'), datetime('now'))
        ''', (item_id, duration_seconds, next_order, PLAYLIST_ID, media_id))
        
        conn.commit()
        conn.close()
        
        # Refresh kiosk cache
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
        
        # Find media ID
        cur.execute('SELECT id FROM media WHERE mediaIdentifier = ?', (full_path,))
        row = cur.fetchone()
        
        if not row:
            conn.close()
            return jsonify({'error': 'Media not found'}), 404
        
        media_id = row[0]
        
        # Remove from playlist
        cur.execute('DELETE FROM playlistItems WHERE mediaId = ? AND playlistId = ?', (media_id, PLAYLIST_ID))
        
        if cur.rowcount == 0:
            conn.close()
            return jsonify({'error': 'Media not in playlist'}), 404
        
        conn.commit()
        conn.close()
        
        # Refresh kiosk cache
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
        
        items = data['items']  # Array of {playlistItemId, order}
        
        conn = get_db_connection()
        cur = conn.cursor()
        
        # Update order for each item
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
        
        # Refresh kiosk cache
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
        # Get all files on disk
        all_files = set()
        for f in os.listdir(VIDEO_DIR):
            ext = os.path.splitext(f)[1].lower()
            if ext in ALLOWED_EXTENSIONS:
                all_files.add(f)

        # Get filenames already in the playlist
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

        # Available = on disk but not in playlist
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
        duration_seconds = int(data.get('duration', 10))

        # Verify file exists on disk
        filepath = os.path.join(VIDEO_DIR, filename)
        if not os.path.exists(filepath):
            return jsonify({'error': f'File {filename} not found on disk'}), 404

        ext = os.path.splitext(filename)[1].lower()
        if ext not in ALLOWED_EXTENSIONS:
            return jsonify({'error': f'File type not allowed'}), 400

        media_type = 'VIDEO' if ext == '.mp4' else 'IMAGE'
        full_path = f"signage_videos/{filename}"

        conn = get_db_connection()
        cur = conn.cursor()

        # Check if media exists in DB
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

        # Check if already in playlist
        cur.execute('SELECT id FROM playlistItems WHERE mediaId = ? AND playlistId = ?', (media_id, PLAYLIST_ID))
        if cur.fetchone():
            conn.close()
            return jsonify({'error': 'Media already in playlist'}), 400

        # Get next order number
        cur.execute('SELECT MAX("order") FROM playlistItems WHERE playlistId = ?', (PLAYLIST_ID,))
        max_order = cur.fetchone()[0]
        next_order = (max_order or -1) + 1

        # Add to playlist
        item_id = str(uuid.uuid4())
        cur.execute('''
            INSERT INTO playlistItems (id, duration, "order", playlistId, mediaId, createdAt, updatedAt)
            VALUES (?, ?, ?, ?, ?, datetime('now'), datetime('now'))
        ''', (item_id, duration_seconds, next_order, PLAYLIST_ID, media_id))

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


@app.route('/thumbnails/<path:filename>')
def serve_thumbnails(filename):
    """Serve thumbnail images for products."""
    return send_from_directory(THUMBNAILS_DIR, filename)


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


# ============ FEATURES API ============

@app.route('/api/features', methods=['GET'])
def get_features():
    """Get all vending machine features."""
    try:
        conn = get_db_connection()
        cur = conn.cursor()
        
        cur.execute('''
            SELECT id, name, value
            FROM vendingMachineFeatures
            WHERE vendingMachineId = ?
            ORDER BY name
        ''', (VENDING_MACHINE_ID,))
        
        features = []
        for row in cur.fetchall():
            features.append({
                'id': row[0],
                'name': row[1],
                'value': row[2]
            })
        
        conn.close()
        return jsonify({'features': features})
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/features/<name>', methods=['PUT'])
def update_feature(name):
    """Update a vending machine feature value."""
    try:
        data = request.get_json()
        if not data or 'value' not in data:
            return jsonify({'error': 'No value provided'}), 400
        
        value = data['value']
        
        conn = get_db_connection()
        cur = conn.cursor()
        
        cur.execute('''
            UPDATE vendingMachineFeatures
            SET value = ?, updatedAt = datetime('now')
            WHERE name = ? AND vendingMachineId = ?
        ''', (value, name, VENDING_MACHINE_ID))
        
        if cur.rowcount == 0:
            conn.close()
            return jsonify({'error': f'Feature "{name}" not found'}), 404
        
        conn.commit()
        conn.close()
        
        refresh_kiosk_cache()
        
        return jsonify({
            'success': True,
            'message': f'Updated {name}',
            'name': name,
            'value': value
        })
    except Exception as e:
        return jsonify({'error': str(e)}), 500


# ============ PRICING API ============

@app.route('/api/prices', methods=['GET'])
def get_prices():
    """Get all product prices with product names."""
    try:
        conn = get_db_connection()
        cur = conn.cursor()
        
        cur.execute('''
            SELECT 
                p.id,
                p.sellingPrice,
                pr.name as productName,
                pr.id as productId,
                vs.slotNumber
            FROM prices p
            JOIN assignedProductPortions app ON p.assignedProductPortionId = app.id
            JOIN vendingSlots vs ON app.vendingSlotId = vs.id
            JOIN vendorProductPortions vpp ON app.vendorProductPortionId = vpp.id
            JOIN vendorProducts vp ON vpp.vendorProductId = vp.id
            JOIN products pr ON vp.productId = pr.id
            WHERE vs.vendingMachineId = ?
            ORDER BY vs.slotNumber
        ''', (VENDING_MACHINE_ID,))
        
        prices = []
        seen = set()
        for row in cur.fetchall():
            price_id = row[0]
            if price_id in seen:
                continue
            seen.add(price_id)
            prices.append({
                'id': price_id,
                'sellingPrice': row[1],
                'productName': row[2],
                'productId': row[3],
                'slotNumber': row[4]
            })
        
        conn.close()
        return jsonify({'prices': prices})
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/prices/<price_id>', methods=['PUT'])
def update_price(price_id):
    """Update a product price."""
    try:
        data = request.get_json()
        if not data:
            return jsonify({'error': 'No data provided'}), 400
        
        conn = get_db_connection()
        cur = conn.cursor()
        
        updates = []
        params = []
        
        if 'sellingPrice' in data:
            updates.append('sellingPrice = ?')
            params.append(data['sellingPrice'])
        
        if not updates:
            return jsonify({'error': 'No fields to update'}), 400
        
        updates.append('updatedAt = datetime("now")')
        params.append(price_id)
        
        cur.execute(f'''
            UPDATE prices
            SET {', '.join(updates)}
            WHERE id = ?
        ''', params)
        
        if cur.rowcount == 0:
            conn.close()
            return jsonify({'error': 'Price not found'}), 404
        
        conn.commit()
        conn.close()
        
        refresh_kiosk_cache()
        
        return jsonify({
            'success': True,
            'message': 'Price updated'
        })
    except Exception as e:
        return jsonify({'error': str(e)}), 500


# ============ PRODUCTS API ============

@app.route('/api/products', methods=['GET'])
def get_products():
    """Get all products with stock levels and images."""
    try:
        conn = get_db_connection()
        cur = conn.cursor()
        
        cur.execute('''
            SELECT 
                vs.id as slotId,
                vs.slotNumber,
                vs.currentProductLevel as stock,
                vs.maxProductCapacity as maxStock,
                pr.name as productName,
                pr.id as productId,
                p.sellingPrice,
                m.mediaIdentifier as thumbnail
            FROM vendingSlots vs
            JOIN assignedProductPortions app ON vs.id = app.vendingSlotId
            JOIN vendorProductPortions vpp ON app.vendorProductPortionId = vpp.id
            JOIN vendorProducts vp ON vpp.vendorProductId = vp.id
            JOIN products pr ON vp.productId = pr.id
            LEFT JOIN prices p ON p.assignedProductPortionId = app.id
            LEFT JOIN productMedia pm ON pm.productId = pr.id
            LEFT JOIN media m ON m.mediaContainerId = pm.mediaContainerId AND m.mediaFormat = 'THUMBNAIL'
            WHERE vs.vendingMachineId = ?
            ORDER BY vs.slotNumber
        ''', (VENDING_MACHINE_ID,))
        
        products = []
        seen_slots = set()
        for row in cur.fetchall():
            slot_id = row[0]
            if slot_id in seen_slots:
                continue
            seen_slots.add(slot_id)
            
            thumbnail = row[7]
            if thumbnail:
                thumbnail = os.path.basename(thumbnail)
            
            products.append({
                'slotId': slot_id,
                'slotNumber': row[1],
                'stock': row[2] or 0,
                'maxStock': row[3] or 10,
                'name': row[4],
                'productId': row[5],
                'price': row[6] or 0,
                'thumbnail': thumbnail
            })
        
        conn.close()
        return jsonify({'products': products})
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/api/products/<slot_id>/stock', methods=['PUT'])
def update_product_stock(slot_id):
    """Update a product's stock level."""
    try:
        data = request.get_json()
        if not data or 'stock' not in data:
            return jsonify({'error': 'No stock value provided'}), 400
        
        stock = int(data['stock'])
        
        conn = get_db_connection()
        cur = conn.cursor()
        
        cur.execute('''
            UPDATE vendingSlots
            SET currentProductLevel = ?, updatedAt = datetime('now')
            WHERE id = ?
        ''', (stock, slot_id))
        
        if cur.rowcount == 0:
            conn.close()
            return jsonify({'error': 'Slot not found'}), 404
        
        conn.commit()
        conn.close()
        
        refresh_kiosk_cache()
        
        return jsonify({
            'success': True,
            'message': 'Stock updated',
            'stock': stock
        })
    except Exception as e:
        return jsonify({'error': str(e)}), 500


if __name__ == '__main__':
    # Check write permissions on startup
    if not os.access(DB_PATH, os.W_OK):
        print(f"WARNING: Database file {DB_PATH} is not writable!")
        print("Run as 'vs' user or fix permissions: chmod 664 {DB_PATH}")
    
    if not os.access(VIDEO_DIR, os.W_OK):
        print(f"WARNING: Media directory {VIDEO_DIR} is not writable!")
    
    print(f"Dev Control Panel starting on http://0.0.0.0:5555")
    print(f"Database: {DB_PATH}")
    print(f"Vending Machine ID: {VENDING_MACHINE_ID}")
    
    # Run Flask on all interfaces, port 5555
    app.run(host='0.0.0.0', port=5555, debug=True)
