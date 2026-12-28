import os
import unittest

from pymongo.mongo_client import MongoClient


class TestMongoDBConnection(unittest.TestCase):
    @unittest.skipUnless(os.getenv("MONGO_DB_URL"), "MONGO_DB_URL is not set")
    def test_connection(self):
        client = MongoClient(os.getenv("MONGO_DB_URL"))
        self.assertEqual(client.admin.command("ping")["ok"], 1.0)


if __name__ == "__main__":
    unittest.main()
