"""Step 2 of the workflow. Pretend to charge the card. Rule: a total above 1000 is declined."""
from decimal import Decimal

LIMIT = Decimal(1000)


def handler(event, context):
    paid = Decimal(str(event["total"])) <= LIMIT
    return {
        "orderId": event["orderId"],
        "paid": paid,
        "reason": "OK" if paid else f"total {event['total']} is above the {LIMIT} limit",
    }
