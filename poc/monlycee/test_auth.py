"""Local-only Monlycée.net / PRONOTE proof of concept.

Prompts for credentials at runtime, prints counts only, and never writes a
credential, timetable, homework item, or grade to disk.
"""

from datetime import date, timedelta
from getpass import getpass
from urllib.parse import urlparse


def main() -> int:
    pronote_url = input("URL directe PRONOTE de ton lycée: ").strip()
    username = input("Identifiant Monlycée.net: ").strip()
    password = getpass("Mot de passe Monlycée.net (non affiché): ")

    parsed_url = urlparse(pronote_url)
    if parsed_url.scheme != "https" or not parsed_url.netloc or not parsed_url.path:
        print("Échec PoC: l'URL PRONOTE directe doit être une adresse HTTPS valide.")
        return 2
    if not username or not password:
        print("Échec PoC: identifiant ou mot de passe manquant.")
        return 2

    try:
        import pronotepy
        from pronotepy.ent import ile_de_france
    except ImportError:
        print("Dépendance absente. Installe requirements.txt puis relance ce script.")
        return 2

    try:
        client = pronotepy.Client(
            pronote_url,
            username=username,
            password=password,
            ent=ile_de_france,
        )
        if not client.logged_in:
            print("Échec PoC: le portail n'a pas authentifié ce compte.")
            return 1

        assignments = client.homework(date.today())
        homework_count = len(assignments or [])

        lessons_count = 0
        days_checked = 0
        for offset in range(14):
            lessons = client.lessons(date.today() + timedelta(days=offset))
            lessons_count += len(lessons or [])
            days_checked += 1
            if lessons_count:
                break

        grades_count = None
        try:
            grades_count = sum(len(period.grades or []) for period in client.periods)
        except Exception:
            # Grades are optional for the PoC; the required gate is homework + timetable.
            pass

        print("Authentification: OK")
        print(f"Devoirs a partir d'aujourd'hui: {homework_count}")
        print(f"Cours trouves sur {days_checked} jours: {lessons_count}")
        print(
            "Notes accessibles: "
            + (f"oui ({grades_count})" if grades_count is not None else "non / indisponible")
        )

        if homework_count == 0 or lessons_count == 0:
            print("Echec: au moins un devoir et un cours sont requis.")
            return 1
        print("POC PASS: devoirs et emploi du temps récupérés. Le développement ENT peut continuer.")
        return 0
    except Exception as error:
        # Avoid printing exception messages, which could include account or school details.
        print(f"Échec PoC pendant l'authentification ou l'extraction ({type(error).__name__}).")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
