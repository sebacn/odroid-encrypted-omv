FROM python:3.13-alpine
COPY hc4_unlock_server.py /usr/local/bin/hc4-unlock-server
USER 10001:10001
ENTRYPOINT ["python3", "/usr/local/bin/hc4-unlock-server"]
CMD ["serve"]
