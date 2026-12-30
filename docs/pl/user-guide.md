[Strona główna](../../README.pl.md) · [English](../en/user-guide.md) · [Instalacja](installation.md)

# Przewodnik użytkownika

## Przeglądanie i zarządzanie plikami

Po zalogowaniu pojedyncze źródło jest wybierane automatycznie; przy kilku źródłach wybierz jedno z nich. Poruszaj się za pomocą ścieżki nawigacyjnej, przełączaj widok listy i siatki, zmieniaj rozmiar elementów oraz sortuj według nazwy, rozmiaru lub daty. Wyszukiwanie obejmuje bieżące źródło i wymaga co najmniej trzech znaków.

Użyj akcji elementu lub zaznacz kilka pozycji, aby je skopiować, przenieść, usunąć lub pobrać. Przy kopiowaniu i przenoszeniu dostępny jest wybór folderu docelowego. Możesz tworzyć foldery, zmieniać nazwy i sprawdzać szczegóły pliku; sumy kontrolne są obliczane na żądanie. Ekran stanu pokazuje konto, zajętość dysku i dostępne możliwości serwera.

Ekran **Status** pokazuje uprawnienia do zapisu w wybranym źródle. **Read-only** oznacza, że możesz przeglądać pliki bez możliwości ich zmiany. Jeśli widzisz **Permissions unavailable**, przeciągnij ekran w dół, aby odświeżyć dane. Tworzenie i zastępowanie plików wymaga różnych uprawnień. Bez prawa do modyfikacji przy konflikcie nazw wybierz **Keep both** (zachowaj oba) lub **Skip** (pomiń). Jeśli podczas zmiany nazwy pliku podasz zajętą nazwę, Quantum doda do niej numer i zachowa oba pliki.

## Szczegóły i gesty na liście

Przytrzymaj jeden plik lub folder w siatce albo na liście i wybierz **Details** (ⓘ) na górnym pasku. Zobaczysz źródło i swoje uprawnienia w tym źródle. Dla pliku możesz zlecić obliczenie SHA-256. Dla folderu wybierz **Calculate size and count**. Licznik obejmuje wszystkie widoczne pliki i podfoldery na każdym poziomie, bez zaznaczonego folderu. Rozmiar to suma rozmiarów plików podanych przez Quantum. Mogą one oznaczać zajęte miejsce na dysku. Aby przerwać, wybierz **Cancel** lub zamknij panel. Aplikacja nie pokazuje częściowej sumy po błędzie odczytu ani po przekroczeniu limitu 100 katalogów, 10 000 elementów lub 45 sekund. Zmiana konta lub źródła przerywa obliczenia. Aby uzyskać nowy wynik, otwórz ponownie panel Details w wybranym źródle.

Na liście przesuń wiersz w prawo, aby otworzyć **Details**, lub w lewo, aby wyświetlić **Quick actions**. To samo menu otworzysz przyciskiem ⋮. Usunięcie wymaga potwierdzenia. Rozpoczynaj gest z dala od krawędzi ekranu. Gesty nie działają w trybie zaznaczania. W **Appearance** ustaw dla każdego kierunku **Details**, **Quick actions** lub **Off**. Aby wyłączyć gesty, wybierz **Off** dla obu kierunków.

## Podgląd i udostępnianie

Otwieraj obrazy w galerii, odtwarzaj filmy i wyświetlaj tekst. Odtwarzanie wideo korzysta z endpointu pobierania serwera i wymaga uprawnienia do pobierania plików. Menu podglądu zawiera również akcje pliku. Możesz utworzyć link serwera z opcjonalnym hasłem i terminem wygaśnięcia, zarządzać istniejącymi linkami lub przekazać lokalne kopie przez menu udostępniania Androida. Przed przekazaniem kopie są pobierane do pamięci podręcznej; transfer przekraczający 100 MiB wymaga potwierdzenia. Folderów nie można przekazać jako kopii.

Możesz udostępnić pliki z innej aplikacji Androida do tego klienta i wybrać folder docelowy wysyłania. Opcja **Open with** przekazuje pobrany plik do innej zainstalowanej aplikacji. Działanie tych funkcji zależy od obsługi intencji Androida i zainstalowanych aplikacji.

## Transfery

Ekran transferów pokazuje postęp. Pobieranie oraz wysyłanie małych plików obsługuje usługa transferu Androida działająca w tle, która wyświetla powiadomienia. Pliki większe niż 10 MiB są wysyłane kolejno w częściach przez proces aplikacji, z możliwością wstrzymania, wznowienia i ponowienia; Android może przerwać wysyłanie po zabiciu aplikacji w tle. Poprawne wstrzymanie w aplikacji zachowuje częściowy plik na serwerze, ale błąd sieci w trakcie części powoduje ponowienie od początku.

Jeśli serwer odrzuci zapisaną sesję przy odblokowaniu, aplikacja raz spróbuje zalogować się zapisanymi danymi. Po zablokowaniu i odblokowaniu aplikacji możesz ponowić wstrzymane lub nieudane wysyłanie dużego pliku na ekranie transferów. Wybierz to samo konto i źródło. Aplikacja sprawdzi aktualne uprawnienia i rozpocznie wysyłanie od początku w nowej sesji. Zastąpienie pliku wymaga też prawa do jego modyfikacji.

Gdy wybierzesz kilka plików, aplikacja poinformuje o pominiętych plikach i wyśle pozostałe, na które masz uprawnienia. Zmiana konta lub źródła zatrzymuje wysyłanie kolejnych plików.

W przypadku konfliktu z istniejącą ścieżką wybierz nadpisanie, pominięcie albo zachowanie obu plików. Miejsce pobierania wybiera się systemowym selektorem pamięci; dostępne lokalizacje i zachowanie zależą od wersji Androida.

## Rozwiązywanie problemów

- **Nie można się połączyć lub zalogować:** sprawdź końcowy adres serwera, dostęp do sieci, konto i uprawnienia. Bez schematu używany jest HTTPS. HTTP wymaga potwierdzenia. Przekierowania i interaktywne logowanie przez dostawcę tożsamości nie są obsługiwane; zobacz [Instalację](installation.md).
- **Transfer się zatrzymuje:** sprawdź ekran transferów i powiadomienia Androida. Podczas wysyłania w częściach utrzymuj aplikację aktywną i sprawdź dostęp do wybranej lokalizacji.
- **Nie można zainstalować aktualizacji:** postępuj zgodnie z prośbą Androida o uprawnienie i sprawdź identyfikator, klucz podpisu oraz wyższy kod wersji APK. Zobacz [Aktualizacje](installation.md#aktualizacje).
- **Wideo się nie odtwarza:** sprawdź, czy konto ma uprawnienie do pobierania plików na serwerze.
- **Nie można otworzyć lub udostępnić pliku:** sprawdź, czy jest zainstalowana odpowiednia aplikacja Androida oraz czy plik lub lokalizacja są dostępne.

Zgłaszając problem, podaj wersję aplikacji, Androida i urządzenie, wersję serwera, kroki odtworzenia oraz treść błędu. Przed udostępnieniem logów usuń hasła, tokeny i prywatne ścieżki. Skorzystaj z [formularza zgłoszenia błędu](https://github.com/Adiker/filebrowser-quantum-mobile/issues/new/choose).
