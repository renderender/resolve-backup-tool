# Resolve Backup Tool

[English](README.md) · Deutsch

<img src="Assets/DiskBackup.png" alt="Resolve Backup Tool App-Icon" width="96">

> [!WARNING]
> **Benutzung auf eigene Gefahr.** Die Software wird in der vorliegenden Form bereitgestellt. Soweit gesetzlich zulässig, schließen die Autoren und Mitwirkenden die Gewährleistung und die Haftung für Datenverlust, beschädigte oder überschriebene Dateien, Ausfallzeiten und sonstige Schäden durch die Nutzung der Software aus.
>
> Der Ausschluss gilt nicht bei Vorsatz, grober Fahrlässigkeit, Verletzung von Leben, Körper oder Gesundheit oder in anderen Fällen zwingender gesetzlicher Haftung.
>
> Bewahre eine unabhängige Sicherung auf und teste die Wiederherstellung, bevor du dich auf eine Kopie verlässt oder Daten ersetzt.

Resolve Backup Tool ist eine native macOS-App für zwei Aufgaben im Schnittalltag:

1. **DaVinci Resolve sichern und auf einen anderen Mac übertragen.** Die App sichert eine lokale Resolve-Projektbibliothek mit ihren Projekten. Auf Wunsch kommen Benutzerpräferenzen, Systempräferenzen und Tastaturbelegungen dazu. Du kannst mehrere Sicherungsstände behalten und auf dem Ziel-Mac auswählen, welche Bestandteile du einspielst.
2. **Medienlaufwerke und Ordner mit rsync sichern.** Ziehe Quelllaufwerke oder Ordner in die App, wähle ein Ziellaufwerk und lass die Warteschlange abarbeiten. Bei weiteren Läufen aktualisiert rsync die geänderten Dateien. Für eine zusätzliche Integritätsprüfung kann die App auch die Inhalte unveränderter Dateien per Prüfsumme vergleichen.

Eine Projektbibliothek enthält die Resolve-Projekte mit ihren Timelines, Schnitten und Verweisen auf Medien. **Das Quellmaterial selbst liegt üblicherweise separat.** Für einen Rechnerwechsel sicherst du deshalb Bibliothek und Einstellungen über die Resolve-Zeile und die Medien über die Laufwerks- oder Ordner-Backups. Falls die Medien auf dem Ziel-Mac unter anderen Pfaden liegen, verknüpfst du sie in Resolve erneut.

## Screenshots

Anonymisierte Aufnahmen der App mit Beispielpfaden.

<img src="docs/images/main-window.jpg" alt="Resolve Backup Tool Hauptfenster mit Zielen für Laufwerks- und Resolve-Backups" width="640">

<img src="docs/images/settings.jpg" alt="Einstellungen für Sprache, Verifizierung, Ausschlüsse und Resolve-Sicherungen" width="480">

## Installation

Voraussetzung ist ein **Mac mit Apple Silicon und macOS 13 oder neuer**. Entpacke das Setup-ZIP, öffne **Install Resolve Backup Tool.app** und klicke auf **Install** oder **Update**. Bei einer Neuinstallation nutzt das Setup automatisch `/Applications`, falls beschreibbar, sonst `~/Applications`. Vorhandene Kopien erkennt es dort anhand der Bundle-ID, auch wenn die App umbenannt wurde. Liegen mehrere Kopien vor, kannst du die zu aktualisierende Installation wählen. Das Update ersetzt die App am bestehenden Pfad und verwendet dieselben Benutzereinstellungen.

Das Setup ist lokal signiert und nicht notariell von Apple geprüft. Die App startet auf Englisch. Unter **Settings → Language** kannst du Deutsch wählen.

## Medienlaufwerke und Ordner sichern

1. Ziehe ein oder mehrere Laufwerke oder Ordner aus dem Finder in die Ablagefläche.
2. Klicke in der Zeile **Drives / Folders** auf **Backup destination** und wähle das Ziellaufwerk.
3. **Compare** zeigt neue, geänderte und unveränderte Dateien. **Start backup** arbeitet die Quellen der Reihe nach ab. Jobkarten zeigen den Dateizähler, den aktuellen Quellpfad und den datenbasierten Fortschritt. Der Gesamtbalken zeigt eine Schätzung für die verbleibende Kopierzeit, sobald die nötigen Daten vorliegen.
4. Über **Log…** kannst du Ergebnisse und Fehler ansehen und speichern.

Aus `/Volumes/FOTOS/` wird bei einem Ziel namens `BACKUP` beispielsweise `/Volumes/BACKUP/FOTOS/`. Die Unterordnerstruktur bleibt erhalten. Dateien, die nur am Ziel liegen, werden behalten. Bereits vorhandene Dateien mit demselben Pfad können beim Backup aktualisiert werden. Quelle und Ziel müssen auf verschiedenen Laufwerken liegen.

Bei Folgesicherungen übernimmt die App geänderte Einträge direkt aus dem aktuellen Vergleich, wenn die Liste im Verhältnis zur Zahl unveränderter Dateien klein ist. Bei unvollständigem Vergleich oder unbrauchbarer Liste läuft rsync erneut über den gesamten Bestand. Ohne Änderungen kann der Kopierlauf entfallen. Eine aktivierte Prüfsummenprüfung umfasst weiterhin die gesamte Quelle. Vermeide während des Laufs Änderungen an Quelle und Ziel. Nach dem Vergleich hinzugefügte oder geänderte Dateien erfordern unter Umständen einen weiteren Lauf. Das Protokoll zeigt Vergleichs- und Kopierdauer getrennt.

Bei der Vollprüfung eines Backup-Jobs prüft rsync zunächst die Dateiliste und die Größen. Die App vergleicht danach die SHA-256-Prüfsummen der einzelnen Datenblöcke auf beiden Laufwerken. Jeder übereinstimmende Block zählt einmal für den Balken, auch innerhalb einer großen Datei. Der Dateizähler steigt nach jeder vollständig geprüften Datei. Die Geschwindigkeit zeigt die geprüfte Datenmenge pro Sekunde. Eine Abweichung stoppt den Job. Der betroffene Pfad steht im Protokoll.

Der Standardvergleich nutzt Dateigröße und Änderungszeit. Unter **Settings** kannst du die Vollprüfung nach jedem Kopiervorgang einschalten. Bei ausgeschalteter Vollprüfung erinnert die App nach zehn erfolgreichen Läufen mit Laufwerken oder Ordnern an eine einmalige Vollprüfung. Ein vollständiger Prüfsummenvergleich liest auch unveränderte Dateien auf beiden Seiten und kann bei großen Medienbeständen entsprechend lange dauern.

Spotlight-Index und Papierkörbe von macOS und Windows sind am Stamm eines Quelllaufwerks standardmäßig ausgeschlossen. Die Ausschlüsse lassen sich einzeln ändern und gelten für Vergleich, Kopie und Vollprüfung. Das Auswerfen externer Laufwerke und der Ruhezustand nach erfolgreichem Abschluss sind optional. Wenn macOS den Zugriff verweigert, hilft der Berechtigungsdialog beim Öffnen der Systemeinstellungen. Manche Pfade unterliegen zusätzlich den Dateirechten des Benutzerkontos.

## Resolve sichern und auf einen anderen Mac übertragen

**Auf dem Quell-Mac**

1. Beende DaVinci Resolve. Wähle in der Resolve-Zeile unter **Backup destination** den Ordner, in dem das Tool `DR_Backup` anlegt.
2. Aktiviere unter **Settings** die gewünschten Benutzerpräferenzen, Systempräferenzen und Tastaturbelegungen. Unter **Version retention** kannst du 1, 5, 10 oder unbegrenzt viele Sicherungsstände wählen.
3. Klicke auf **Database & preferences**, um Resolve direkt zu sichern. Mit dem Kästchen **Backup** nimmst du Resolve einmalig in den nächsten Lauf der normalen Warteschlange auf.
4. Das Tool sucht unter `~/Library/Application Support/Blackmagic Design/DaVinci Resolve` und `/Library/Application Support/Blackmagic Design/DaVinci Resolve` nach `Resolve Project Library` und `Resolve Disk Database`. Bei mehreren Treffern helfen Pfad, Projektzahl und eine Vorschau der Projektnamen bei der Auswahl.

**Auf dem Ziel-Mac**

1. Beende Resolve, wenn du in vorhandene Bibliotheken oder Einstellungen einspielst. Öffne **Tools → Restore Resolve database…** und wähle `DR_Backup` oder dessen übergeordneten Ordner.
2. Wähle die Version anhand ihres Zeitstempels. Prüfe die Projektvorschau der Sicherung und der Zielbibliothek. Bei mehreren erkannten Zielbibliotheken wählst du den produktiven Pfad ausdrücklich.
3. Wähle Projektbibliothek, Benutzerpräferenzen, Systempräferenzen und Tastaturbelegungen einzeln aus. Es lassen sich auch nur die Einstellungen übernehmen. Die verfügbare Auswahl hängt vom Sicherungsstand ab. Prüfe Systempräferenzen besonders, wenn Medienpfade oder angeschlossene Hardware auf dem Ziel-Mac anders sind.
4. Bei der produktiven Wiederherstellung wird die Bibliothek als Ganzes ersetzt. Standardmäßig bietet die App vorher eine verifizierte Sicherung der bisherigen Bibliothek an einem frei gewählten Ziel an. Alternativ lässt sich die neue Bibliothek separat ablegen und anschließend über **Project Libraries → Connect** in Resolve verbinden.

Die automatische Suche deckt lokale Bibliotheken an den genannten Standardpfaden ab. Für benutzerdefinierte Bibliothekspfade, Netzwerk- und Cloud-Bibliotheken gibt es derzeit keinen automatisierten Transfer. Das Tool importiert keine separat gespeicherten Medien, die Resolve-Registrierung anderer Bibliotheken oder Bin-Ansichten als eigenen Einstellungstyp. Einzelprojekte lassen sich in Resolve über Projektdateien oder Projektarchive exportieren und importieren.

## Entwicklung

Voraussetzungen sind macOS und die Xcode Command Line Tools. Im Repository ausführen:

| Befehl | Ergebnis |
|---|---|
| `./build-app.sh` | App unter `build/Resolve Backup Tool.app` |
| `./build-setup.sh` | GUI-Installer unter `build/Install Resolve Backup Tool.app` |
| `./test-backup.sh` | Regressionstests gegen temporäre Verzeichnisse und das verfügbare rsync |

Beende Resolve vor den Regressionstests. Sie prüfen unter anderem Kopie und Verifizierung, Stopp, Versionsaufbewahrung, die Erkennung von Bibliotheken und die Wiederherstellung mit Testdaten. Der Swift-Code lässt sich über `Package.swift` in Xcode öffnen. Die App nutzt Homebrew-rsync, wenn es an einem der Standardpfade installiert ist, sonst das macOS-eigene rsync.

`Sources/DiskBackup/` enthält die App und die Backup-/Restore-Logik. `Setup/` enthält den Installer. `Tests/` enthält die Regressionstests. Das Repository enthält Quellcode und Buildskripte. Lokale Build-Ausgaben, installierte Apps, Einstellungen und Backup-Archive gehören nicht hinein.
