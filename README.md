# LiquidGlassFolders6 (iOS 6 / armv7)

Tweak SpringBoard riêng cho **iPhone 4S chạy iOS 6**, biến thư mục ứng dụng mở ra thành **khung kính vuông bo tròn nổi giữa màn hình** giống các dòng iOS đời cao (iOS 17–26) và đồng bộ với `LiquidGlassDock6`.

## Tính năng
- Phóng to mượt từ đúng vị trí icon thư mục ra giữa màn hình (`0.30s`) và thu gọn ngược lại đúng vào icon khi đóng (`0.24s`).
- Nền Home Screen làm mờ (`vImage` blur siêu nhẹ, tốn ~4ms & ~38KB RAM).
- Giữ nguyên icon thư mục từ theme ngoài màn hình chính.
- Lưới app 3×3 có vuốt trang + chấm trang (khi >9 app), hiển thị badge thông báo, chạm tên thư mục để đổi tên.
- Nhấn nút Home hoặc chạm vùng mờ bên ngoài để đóng; giữ lâu app bên trong khung (hoặc rung icon ngoài màn hình chính) sẽ chuyển về trình kéo-thả gốc iOS 6 chống Safe Mode.

## Build tự động ra `.deb` trên GitHub Actions
1. Tạo 1 repo mới trên GitHub (ví dụ `LiquidGlassFolders6`).
2. Đẩy toàn bộ các file trong thư mục `LiquidGlassFolders6/` (gồm cả `.github/workflows/main.yml`) lên nhánh `main`.
3. Vào tab **Actions** → tải Artifact **`LiquidGlassFolders6-deb`** → cài `.deb` trên iPhone 4S bằng iFile/Filza rồi **Respring**.
