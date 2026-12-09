# Trả lời Google Home certification — [msmart-ed122] Company Profile Review

Google từ chối chứng nhận vì 3 lý do: (1) website công ty không cho thấy công ty làm thiết bị / dịch vụ IoT, (2) logo công ty khác logo trên website công ty, (3) hai thương hiệu MSmart và Newmoon22 Studios chưa rõ quan hệ.

Hướng thống nhất: **Newmoon22 Studios là công ty, MSmart là thương hiệu (sản phẩm) nhà thông minh của công ty.**

## Việc cần làm trước khi gửi thư

1. **newmoon.cloud** (website công ty, không nằm trong repo này): thêm mục/trang giới thiệu **MSmart — nền tảng nhà thông minh (IoT)** của Newmoon22 Studios, dùng logo MSmart, mô tả bộ điều khiển trung tâm + MSmart Cloud + ứng dụng + Google Home, và liên kết tới https://msmart.newmoon.cloud. Hiện trang chỉ ghi "intelligent apps and magical games" nên Google không thấy sản phẩm IoT nào.
2. **msmart.newmoon.cloud** (thư mục `web/` của repo, đã sửa ngày 2026-12-08): mục "Về chúng tôi", dòng "MSmart là thương hiệu của Newmoon22 Studios" ở chân mọi trang; bỏ camera (sản phẩm không còn hỗ trợ), thêm máy lọc nước Bluetooth. **Cần triển khai bản mới lên hosting.**
3. **Google Home Developer Console → Company profile**: logo công ty phải **giống hệt** logo đang hiển thị trên website công ty đã khai (newmoon.cloud → logo Newmoon22 Studios). Logo MSmart chỉ dùng cho integration / app. Tên công ty: Newmoon22 Studios; website: https://newmoon.cloud.
4. Kiểm tra lại mọi chỗ khai trong Console (tên nhà phát triển, email hỗ trợ, link chính sách quyền riêng tư) đều thống nhất "Newmoon22 Studios" + "MSmart".

## Thư gửi ha-certification@google.com

Tiêu đề: `[msmart-ed122] Company Profile Review`

Thay các chỗ `<...>`. Chỉ giữ những gì đúng sự thật.

```
Hello Google Home Certification team,

Thank you for reviewing our integration (project msmart-ed122). Below is the clarification you requested.

1. Relationship between MSmart and Newmoon22 Studios
Newmoon22 Studios is our company. MSmart is the smart-home brand (product line) of Newmoon22 Studios.
They are the same company, not two separate businesses. This is now stated on both websites:
- Company website: https://newmoon.cloud  (<section/page that introduces MSmart>)
- MSmart product website: https://msmart.newmoon.cloud  ("About us" section and the footer of every page:
  "MSmart is a brand of Newmoon22 Studios")

2. Our smart home / IoT offering
Newmoon22 Studios develops and operates the MSmart smart-home (IoT) platform:
- MSmart home controller: a home hub installed in the customer's home that connects Zigbee 3.0 devices
  (wall switches, lights, plugs, curtains, door/occupancy/temperature sensors) and Bluetooth water purifiers.
  The controller software is developed by us and connects securely (outbound WebSocket over TLS) to our cloud.
  <Describe accurately how customers get the controller, e.g. supplied and installed by Newmoon22 Studios.>
- MSmart Cloud: our IoT cloud service that connects each home controller to the internet, stores device state,
  runs scenes and automations, and sends alerts.
- MSmart app (iOS and Android): control, scenes, automations, alerts, and sharing a home with family members.
- Google Home cloud-to-cloud integration (this project): OAuth account linking, SYNC/QUERY/EXECUTE/DISCONNECT,
  Report State and Request Sync through the HomeGraph API.
Product pages: https://msmart.newmoon.cloud/devices.html (supported devices) and
https://msmart.newmoon.cloud/app.html (app and Google Home linking).

3. Company logo
We have updated the company logo in the Developer Console so that it matches the logo on our company
website (newmoon.cloud). The MSmart logo is used only for the MSmart integration and app.

Please let us know if you need anything else (for example product photos, a demo video, or test accounts).

Best regards,
<Name>
<Title>, Newmoon22 Studios
<info@newmoon.cloud>
```

Lưu ý: Google ghi rõ việc công ty **làm thiết bị thông minh / dịch vụ IoT** là yêu cầu bắt buộc. Thư trên mô tả MSmart là **dịch vụ IoT** (bộ điều khiển, cloud, app) và không nói công ty sản xuất công tắc/cảm biến, vì thiết bị Zigbee là của các hãng khác (VSmart, Aqara, Tuya…). Nếu công ty có cung cấp/lắp đặt bộ điều khiển trung tâm cho khách, ghi rõ vào chỗ `<...>` ở mục 2 — đó là điểm Google cần thấy nhất.
