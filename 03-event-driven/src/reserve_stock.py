"""Step 1 of the workflow. Pretend to reserve stock; always succeeds."""


def handler(event, context):
    return {**event, "reserved": True}
