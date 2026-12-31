# KodYazilim120: İki Lokasyonlu Windows Server Laboratuvarı

[English](README.md) | **Türkçe**

İki ofisli bir şirketin ağı nasıl çalışır, görmek için tek bilgisayarda bir tane kurdum. İstanbul merkez, Ankara şube, aralarında VPN tüneli var. Sekiz sanal makine VirtualBox 7.2.18 üzerinde çalışıyor, kurulumu PowerShell 5.1 betikleri yapıyor.

Bu bir öğrenme projesi. Gerçek bir şirkette böyle bırakmayacağım yerleri [bilinen sınırlar](#bilinen-sınırlar) bölümüne yazdım.

![Ağ topolojisi](docs/images/topology.png)

## Makineler

| Makine | İşletim sistemi | Adres | Görev |
|---|---|---|---|
| `IST-DC01` | Server 2022 | `10.120.10.10` | Etki alanı denetleyicisi, Global Catalog, DNS, DHCP, yedekleme |
| `IST-SRV01` | Server 2022 | `10.120.10.20` | Dosya sunucusu, FSRM, yazdırma sunucusu, IIS, WSUS |
| `IST-RTR01` | Server 2022 | `10.120.10.1` / WAN `192.168.1.120` | RRAS, NAT, VPN sunucusu, NPS/RADIUS |
| `IST-CL01` | Windows 10 Enterprise | DHCP | İstanbul istemcisi |
| `ANK-DC01` | Server 2022 | `10.120.20.10` | İkinci yazılabilir etki alanı denetleyicisi, Global Catalog, DNS, DHCP |
| `ANK-RTR01` | Server 2022 | `10.120.20.1` / WAN `192.168.1.121` | RRAS, NAT, site-to-site tünelini başlatan taraf |
| `ANK-CL01` | Windows 10 Enterprise | DHCP | Ankara istemcisi |
| `VPN-CL01` | Windows 10 Enterprise | WAN `192.168.1.150` | Uzaktan çalışan, etki alanına üye değil |

| Ağ | Aralık |
|---|---|
| İstanbul LAN | `10.120.10.0/24` |
| Ankara LAN | `10.120.20.0/24` |
| Simüle WAN | `192.168.1.0/24` |
| Site-to-site bağlantısı | `10.120.254.0/30` |
| Uzaktan VPN havuzu | `10.120.200.0/24` |

<img src="docs/images/virtualbox-vms.png" alt="VirtualBox'taki sekiz makine" width="280">

Etki alanı `kodyazilim120.local`. İçinde altı departmana dağılmış 20 hayali kullanıcı var: `Yazilim`, `Sistem`, `IK`, `BilgiIslem`, `Test` ve `Satis`.

## Uzaktan erişim

![Uzaktan erişim akışı](docs/images/vpn-access-flow.png)

Yalnızca `GRP_VPN_Gelistiriciler` üyeleri (Yazılım ve Test departmanları) bağlanabilir. Erişim üç katmanda sınırlanıyor:

1. **Kimlik:** NPS, `Kod120-VPN-Developers` ağ ilkesini uyguluyor.
2. **Paket filtreleri:** VPN istemcileri üç sunucuya ulaşabiliyor: iki etki alanı denetleyicisi ve `IST-SRV01`.
3. **Yönetim güvenlik duvarı:** yönlendiriciler WinRM'i yalnızca yerel alt ağlardan kabul ediyor, VPN havuzu dışarıda kalıyor.

| Kullanıcı | Departman | Sonuç | NPS olayı |
|---|---|---|---|
| `ademir` | Yazılım | Bağlandı, 3/3 izinli port açık, 2/2 WinRM portu engelli | `6272` |
| `nyavuz` | Test | Bağlandı, 3/3 izinli port açık, 2/2 WinRM portu engelli | `6272` |
| `hcelik` | İK | Reddedildi, istemci hatası `812` | `6273`, reason 65 |
| `skurt` | Satış | Reddedildi, istemci hatası `812` | `6273`, reason 65 |

İki ret şöyle oluşuyor: İK ve Satış hesapları VPN grubunda değil, bu yüzden benim ilkem onlarla eşleşmiyor. İstek, NPS ile hazır gelen `Connections to Microsoft Routing and Remote Access server` ilkesine düşüyor ve orada reddediliyor. Olay metni kullanıcının dial-in ayarını suçluyor ama bu yanıltıcı: `msNPAllowDialin` alanı iki hesapta da boş.

![Event 6272: nyavuz için erişim izni](docs/images/nps-event-6272.png)

![Event 6273: hcelik için erişim reddi](docs/images/nps-event-6273.png)

## Grup ilkeleri

| GPO | Hedef | Etkisi |
|---|---|---|
| `GPO_Domain_Password_Policy` | Tüm etki alanı | En az 10 karakter, karmaşıklık, son 12 parola, 5 hatalı denemede 30 dakika kilit |
| `GPO_Disable_USB_Storage` | İK | Tüm çıkarılabilir depolamayı engeller |
| `GPO_Software_Restriction` | Satış | `utorrent.exe` ve `steam.exe` engellenir |
| `GPO_Local_Admin_Rights` | Yazılım ve Test bilgisayarları | `GRP_Lokal_Adminler` yerel yöneticilere eklenir |
| `GPO_Deploy_Printers` | Tüm kullanıcılar | Departmana uygun yazıcıyı bağlar |
| `GPO_WSUS_Client_Config` | Tüm bilgisayarlar | 8530 portundaki WSUS'a yönlendirir, kurulum saati 03:00 |
| `GPO_WSUS_Ring_*` (6 GPO) | Departman başına bir tane | Departmanı bir güncelleme halkasına atar |

![Group Policy Management'ta GPO listesi](docs/images/gpo-list.png)

Üç WSUS halkası var. `Test_Ring` (Bilgi İşlem) otomatik onaylanıyor. `Production_Yazilim_Test`, en az 7 günlük pilot kullanımdan sonra elle onaylanıyor. `Production_Diger` (İK, Satış, Sistem) de elle onaylanıyor.

## Dosya, yazdırma ve yedekleme

`IST-SRV01` üzerinde `D:\SirketPaylasim` altında altı paylaşım var. Access-Based Enumeration, kullanıcının açamayacağı klasörleri gizliyor. `Ortak` 20 GB kesin kotalı; medya, betik ve çalıştırılabilir dosya kabul etmiyor. `IK` 50 GB esnek kotalı; arşiv ve disk kalıbı kabul etmiyor. Kota uyarıları yerel bir SMTP alıcısına gidiyor ve `.eml` olarak saklanıyor.

Aynı sunucu dört yazıcı paylaşıyor. Sürücüler önceden yüklendiği için standart kullanıcı yönetici onayı olmadan bağlanabiliyor.

`IST-DC01`, `wbadmin` ile her gün 02:00'de System State yedeği alıyor.

## Test sonuçları

| Alan | Sonuç | Kanıt dosyası |
|---|---|---|
| AD replikasyonu | 5 bölüm, iki yön, 10/10 ve 0 hata | `AD-Ankara-health.json`, `AD-replication-summary.txt` |
| RIPv2 rotaları | Her yönlendirici karşı şehrin ağını öğrendi | `IST-RTR01-RIP-validation.json`, `ANK-RTR01-RIP-validation.json` |
| VPN erişimi | 4/4 departman senaryosu beklendiği gibi | `VPN-functional-tests.json` |
| NPS kararları | 2 izin, 2 ret kaydı | `NPS-vpn-evidence.json` |
| Dosya sunucusu | Kota, dosya engeli ve 2 e-posta uyarısı geçti | `Storage-functional-tests.json` |
| Yazıcı kuyrukları | 4/4 iş TCP/9100 üzerinde yakalandı | `Printer-functional-tests.json` |
| Yedekleme | İş 0 sonucuyla bitti | `SystemState-backup-test.json` |
| İstanbul istemcisi | 23/23 kontrol | `IST-CL01-tests.json` |
| Ankara istemcisi | 23/23 kontrol | `ANK-CL01-tests.json` |

`VPN-functional-tests.json` dosyasının en üstünde `"Passed": false` yazıyor. İstemci bu dosyayı sunucu günlüğü okunmadan önce yazdığı için yalnızca istemci denemelerinin geçtiğini kaydediyor. Testi `NPS-vpn-evidence.json` tamamlıyor.

`IST-CL01` üzerinde kullanıcı ilkelerini üç gerçek oturumla da kontrol ettim (`ademir`, `hcelik`, `skurt`). O çıktılar burada yok.

**Test edilmeyen:** `ANK-CL01` üzerinde `nyavuz` ile etkileşimli oturum kaydı almadım. Bu istemcide ilke ön koşulları kontrol edildi, gerçek bir kullanıcı oturumunun sonucu kontrol edilmedi.

## Karşılaştığım sorunlar

**Büyük AD paketleri tünelde takılıyordu.** Siteler arasında replikasyon ve LDAP trafiği duruyordu. `ANK-DC01` LAN arayüzünde kalıcı MTU 1360 ayarı sorunu çözdü.

**Soğuk açılışta Error 913.** `IST-RTR01` üzerindeki L2TP miniport RRAS için hazır değildi. RAS ve yönlendirme için etkinleştirdim, `RouterType=7` ayarladım ve temiz yeniden başlattım.

**VPN istemcileri Ankara'ya ulaşamıyordu.** `ANK-DC01` tarafında VPN havuzuna dönüş yolu yoktu. `ANK-RTR01` üzerine `10.120.200.0/24` için kalıcı rota ekledim.

**`rasdial /DISCONNECT` bağlantıyı kesmiyordu.** `/PHONEBOOK:` parametresiyle yalnızca yardım metni basıyordu. Parametreyi kaldırıp 3 saniye bekleme ekledim. Windows 10 ayrıca beklediğim `691` yerine `812` döndürüyor. Test ikisini de kabul ediyor ama sunucuda `6273` olayını şart koşuyor.

**Hâlâ açık: adres havuzu çakışması.** `ANK-RTR01` yeniden bağlandığında bazen `10.120.254.2` yerine uzaktan VPN havuzundan adres alıyor ve VPN filtrelerine takılıyor. Nedenini belgeledim. Çözüm, site-to-site havuzunu ayırmak ve bu adresi sabit atamak.

## Bilinen sınırlar

- VPN, önceden paylaşılan anahtar ve MS-CHAPv2 kullanıyor. İkisinin yerini de sertifika almalı.
- `IST-RTR01` yönlendirme, VPN ve NPS'i birlikte çalıştırıyor, yani tek hata noktası.
- Laboratuvardaki bütün hesaplar tek parola kullanıyor, yönetici ve dizin geri yükleme modu dahil. Gerçek bir ağda hepsi ayrı olmalı.
- Yerel ağa takılan cihazların kimliği doğrulanmıyor.
- `DisallowRun` yalnızca dosya adına bakıyor, programın adını değiştirmek engeli aşar. AppLocker veya WDAC daha güçlü olur.
- Kanıtlar yedek almayı kapsıyor, yedekten dönmeyi kapsamıyor.

## Yol haritası (v2, henüz kurulmadı)

1. Kerberos makine kimlik doğrulamalı IPsec Domain Isolation
2. MAC adresine göre DHCP izin listesi (düzen için yararlı, ama MAC adresi taklit edilebilir)
3. Mevcut NPS rolüyle IEEE 802.1X
4. AD CS ve sertifika tabanlı IKEv2 VPN
5. Dosyalar için DFS, merkezi log için Wazuh veya Elastic

## Depo yapısı

```text
scripts/
  host/               VirtualBox tarafında VM yaşam döngüsü
  bootstrap/          Katılımsız misafir kurulumu ve betik çalıştırıcı
  active-directory/   Etki alanı, OU, kullanıcı, GPO
  services/           Dosya, yazıcı, IIS, WSUS, yedekleme
  networking-vpn/     RRAS, NPS, site-to-site ve uzaktan VPN
  clients/            İstemci yapılandırması
  validation/         İşlev testleri
config/               Hayali kullanıcı listesi, örnek ayar dosyası
evidence/             Test çıktıları
docs/images/          Diyagramlar
```

Kurulum sırasında her makine `Runner.ps1`'i dakikada bir çalıştırıyor. Makinenin betiği başarılı olana kadar tekrar deniyor, SHA-256 özetiyle de aynı sürümü ikinci kez çalıştırmıyor. `Laboratuvari-Baslat.ps1`, `Laboratuvar-Durumu.ps1` ve `Laboratuvari-Kapat.ps1` laboratuvarı başlatıyor, durumunu gösteriyor ve kapatıyor.

Sekiz sanal makineye toplam 18 GB RAM ayrılmış. Windows kalıpları, parolalar ve önceden paylaşılan anahtar bu depoda yer almıyor. `config/lab-config.example.json` içinde parola ve anahtar yerine yer tutucular var, kendi değerlerini senin yazman gerekiyor.

Betikler okunmak için burada, olduğu gibi çalıştırılmak için değil. Laboratuvarda hepsi tek bir paylaşımlı klasörde duruyordu. Sanal makineleri oluşturma adımı ve birkaç yardımcı betik depoda yok.
