"""Manage FixMate AI entitlements with authorized Firebase admin credentials."""

import argparse
import os
from getpass import getpass

import firebase_admin
from dotenv import load_dotenv
from firebase_admin import auth, firestore


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["create-evaluator", "set-access"])
    parser.add_argument("email")
    parser.add_argument("--tier", choices=["free", "premium", "evaluator"])
    args = parser.parse_args()
    if args.action == "set-access" and not args.tier:
        parser.error("set-access requires --tier.")
    if args.action == "create-evaluator" and args.tier:
        parser.error("create-evaluator automatically sets the evaluator tier.")
    load_dotenv()
    project = os.environ.get("FIREBASE_PROJECT_ID")
    if not project:
        parser.error("Set FIREBASE_PROJECT_ID before running this command.")
    firebase_admin.initialize_app(options={"projectId": project})
    store = firestore.client()
    if args.action == "create-evaluator":
        password = getpass("Evaluator password (at least 12 characters): ")
        if len(password) < 12 or password != getpass("Confirm password: "):
            parser.error("The password is too short or did not match.")
        try:
            user = auth.create_user(email=args.email, password=password)
        except auth.EmailAlreadyExistsError:
            parser.error("The account already exists. Use set-access with --tier evaluator.")
        tier = "evaluator"
    else:
        try:
            user = auth.get_user_by_email(args.email)
        except auth.UserNotFoundError:
            parser.error("Create the Firebase Authentication user first.")
        tier = args.tier
    store.collection("accounts").document(user.uid).set({"tier": tier}, merge=True)
    print(f"Assigned {tier} access to UID {user.uid} in {project}.")


if __name__ == "__main__":
    main()
