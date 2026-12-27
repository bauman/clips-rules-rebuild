"""Tests for Router query functions.

clipspy ships no router test module, which is how `Environment.unread_router`
reached 1.0.6 calling a function that does not exist: `lib.UnReadRouter`, where
CLIPS declares `UnreadRouter` and clipspy's own cdef declares `UnreadRouter`.
The arity was always correct, so the failure is an AttributeError on the first
call rather than a TypeError, and nothing exercised it.
"""
import unittest

from clips import Environment, Router


class RecordingRouter(Router):
    """Records what the Environment asked of it."""

    def __init__(self, name):
        super().__init__(name, 30)
        self.read_calls = 0
        self.unread_calls = []

    def query(self, name):
        return name == self.name

    def read(self, _name):
        self.read_calls += 1
        return ord('x')

    def unread(self, _name, char):
        self.unread_calls.append(char)
        return char


class TestRouters(unittest.TestCase):
    def setUp(self):
        self.env = Environment()
        self.router = RecordingRouter('test-router')
        self.env.add_router(self.router)
        self.router.activate()

    def test_read_router(self):
        """Environment.read_router calls the router's read callback."""
        self.assertEqual(self.env.read_router('test-router'), ord('x'))
        self.assertEqual(self.router.read_calls, 1)

    def test_unread_router(self):
        """Environment.unread_router calls the router's unread callback.

        Regression test: this raised AttributeError in every release up to
        1.0.6 because routers.py called lib.UnReadRouter, which does not exist.
        """
        self.assertEqual(self.env.unread_router('test-router', ord('x')), ord('x'))
        self.assertEqual(self.router.unread_calls, [ord('x')])
