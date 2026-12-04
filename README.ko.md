# Azure WordPress를 코드로 배포하기

Microsoft AI School 클라우드 컴퓨팅 수업에서는 Azure VM에 WordPress를 **손으로** 설치했습니다. 포털에서 리소스 그룹과 VM을 만들고, SSH로 접속해 Apache, PHP, DB를 설치하고, `wp-config.php`를 직접 수정하고, certbot으로 HTTPS를 설정했습니다. 이 저장소는 같은 과정을 **Bicep**(Azure의 IaC 언어)과 **cloud-init**으로 바꿔서 **명령어 한 줄로** 배포합니다. 수업 실습에서 비어 있던 보안과 비용 관리도 함께 보완했습니다.

[English README](README.md)

```powershell
./scripts/deploy.ps1     # 배포 약 3분 + WordPress 자동 설치 5~10분
./scripts/destroy.ps1    # 전부 삭제
```

## 실제 배포 화면 (2026년 12월)

**HTTPS로 열린 사이트** (VM의 Azure DNS 이름으로 Let's Encrypt 인증서 발급)

![WordPress HTTPS](docs/screenshots/01-wordpress-https.png)

**템플릿이 만든 리소스**

![리소스 그룹](docs/screenshots/02-resource-group.png)

**인바운드 규칙:** HTTP와 HTTPS는 인터넷에 열려 있고, SSH는 관리자 IP 하나만 허용해요. 나머지는 전부 `DenyAllInBound`로 막혀요.

![NSG 규칙](docs/screenshots/03-nsg-rules.png)

## 수업 실습 vs 이 저장소

| | 수업 실습 (포털에서 수동) | 이 저장소 |
|---|---|---|
| 절차 | 55쪽짜리 단계별 가이드 | `./scripts/deploy.ps1` 한 줄 |
| 재현성 | 매번 다시 클릭 | 실행할 때마다 같은 결과, 템플릿을 Git으로 관리 |
| SSH(22번 포트) | **인터넷 전체**에 열림 | **내 IP에만** 열림 (자동으로 감지) |
| 로그인 | SSH 키 | SSH 키만 허용, 비밀번호 로그인 차단 |
| DB 비밀번호 | 직접 정해서 입력하고 `wp-config.php`에 붙여넣기 | **VM 안에서 무작위 생성**. 템플릿, 배포 기록, Git 어디에도 남지 않음 |
| DB | VM 안의 MariaDB | VM 안의 MySQL, 외부 접속 차단 (3306 포트 닫힘) |
| HTTPS | certbot 수동 실행 | Azure DNS 이름으로 **자동 발급**, HTTP는 HTTPS로 리디렉션 |
| 보안 업데이트 | 다루지 않음 | `unattended-upgrades`로 자동 설치 |
| 비용 관리 | VM 끄는 걸 기억해야 함 | **매일 밤 23시 자동 종료**, 명령어 한 줄로 삭제 |
| 모니터링 | 다루지 않음 | CPU 80% 초과 시 이메일 알림 (선택) |

## 구성 파일

- `infra/main.bicep`: NSG, 가상 네트워크, DNS 이름이 붙은 공용 IP, NIC, VM(신뢰할 수 있는 시작), 자동 종료 일정
- `infra/monitoring.bicep`: CPU 알림 (선택)
- `infra/cloud-init.yaml`: 첫 부팅 때 웹 서버, DB, WordPress, HTTPS 인증서를 자동으로 설치
- `scripts/deploy.ps1`: Azure CLI 확인 → SSH 키 확인 → 내 공용 IP 조회 → 배포
- `scripts/check.ps1`: 사이트가 뜰 때까지 기다림
- `scripts/destroy.ps1`: 리소스 목록을 보여주고 확인을 받은 뒤 리소스 그룹 삭제

## 비용

수업 자료 기준으로 `Standard_DS1_v2` VM을 계속 켜 두면 **한 달에 약 60달러**입니다. 그래서 매일 밤 자동으로 끄고, 테스트가 끝나면 `destroy.ps1`로 전부 지우도록 만들었습니다. VM을 꺼도 디스크와 고정 공용 IP 요금은 계속 나가기 때문에, 다 쓰면 리소스 그룹을 삭제해야 합니다.

## 실제로 배포하면서 찾은 버그

첫 배포에서 사이트는 HTTP로 열렸지만 HTTPS는 끝내 적용되지 않았습니다. 로그를 보니 certbot이 실행된 흔적 자체가 없었습니다. 인증서 발급이 실패한 게 아니라 **아예 실행되지 않은** 거였습니다.

설치 스크립트는 `"true"`(소문자)와 비교하는데, 템플릿에서 쓴 ARM의 `string()` 함수는 불리언 `true`를 **`"True"`**(대문자)로 바꿉니다. 그래서 조건문을 통과하지 못하고 HTTPS 단계를 조용히 건너뛰었습니다. VM 안에서 `ENABLE_HTTPS="True"`를 직접 확인한 뒤 이렇게 고쳤습니다.
- Bicep에서 `enableHttps ? 'true' : 'false'`로 정확한 값을 넘기기
- 스크립트에서 대소문자 구분 없이 비교하기 (이중 안전장치)
- 건너뛸 때 `HTTPS skipped` 로그를 남겨서 같은 문제가 조용히 지나가지 않게 하기

린트와 shellcheck 같은 CI 검사는 이 버그가 있는 상태에서도 모두 통과했습니다. 파일 하나하나는 문법상 문제가 없었기 때문입니다. **실제 배포를 해봐야만 드러나는 문제**였습니다.

## CI (GitHub Actions)

Azure 구독 없이도 푸시할 때마다 자동으로 검사합니다.
- Bicep: `az bicep build`, `az bicep lint`
- cloud-init: YAML 구조 검사, 설치 스크립트 `bash -n`과 **shellcheck**
- PowerShell: **PSScriptAnalyzer**

## 다음에 추가하고 싶은 것

- VM 안의 MySQL 대신 **Azure Database for MySQL** 사용 (백업과 패치를 Azure가 관리)
- **Azure Monitor Agent**로 Apache 로그와 syslog를 Log Analytics에 수집
- **OpenID Connect**로 GitHub Actions에서 바로 배포 (Azure 비밀번호를 GitHub에 저장하지 않음)
