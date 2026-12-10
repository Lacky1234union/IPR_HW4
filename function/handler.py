import base64
import json
import uuid
from functools import lru_cache

from botocore.exceptions import BotoCoreError, ClientError
from common import create_clients, log, missing_object, settings_from_env, validate_input


@lru_cache(maxsize=1)
def clients():
    return create_clients()


def response(status, data):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json; charset=utf-8"},
        "body": json.dumps(data, ensure_ascii=False),
    }


def handler(event, context):
    try:
        body = event["body"]
        if event.get("isBase64Encoded"):
            body = base64.b64decode(body, validate=True)
        request = json.loads(body)
        if not isinstance(request, dict):
            raise ValueError("Ожидается JSON-объект")
        if "task" in request:
            text, delay = validate_input(request["task"])
            task_id = uuid.uuid4().hex
        else:
            task_id = request.get("task_id")
            if not isinstance(task_id, str) or uuid.UUID(task_id).hex != task_id:
                raise ValueError("Некорректный task_id")
    except (ValueError, TypeError, KeyError) as error:
        return response(400, {"error": str(error)})

    settings = settings_from_env()
    sqs, s3 = clients()
    try:
        if "task" in request:
            sqs.send_message(QueueUrl=settings.queue_url, MessageBody=json.dumps({
                "task_id": task_id, "text": text, "delay_seconds": delay,
            }))
            return response(202, {"task_id": task_id, "status": "accepted"})

        obj = s3.get_object(Bucket=settings.result_bucket, Key=settings.result_key(task_id))
        with obj["Body"] as stream:
            return response(200, json.load(stream))
    except ClientError as error:
        if missing_object(error):
            return response(404, {"status": "not_ready_or_unknown"})
        log("aws_error", error=error.response["Error"]["Code"])
    except BotoCoreError as error:
        log("aws_error", error=type(error).__name__)
    return response(503, {"error": "cloud storage or queue unavailable"})
