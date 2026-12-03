import os

from dotenv import load_dotenv
from flask import Flask

load_dotenv("config/.env")
DB_PASSWORD = os.environ["DB_PASSWORD"]

app = Flask(__name__)


@app.get("/")
def index():
    return "ok"


@app.get("/users")
def users():
    return []
