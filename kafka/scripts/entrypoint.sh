#!/bin/bash

# Entrypoint of the Kafka image.
#
# KubeDB doesn't use it: the operator sets the command of every container that runs this image
# (kafka-init's setup.sh and launch.sh), which overrides both ENTRYPOINT and CMD.
#
# With arguments, it runs them, e.g. `docker run <image> kafka-topics.sh --version`.
# Without arguments, it starts a single combined (broker and controller) KRaft node, configured
# from KAFKA_* environment variables: KAFKA_LOG_RETENTION_HOURS=24 becomes log.retention.hours=24,
# with "__" for "_" and "___" for "-" in property names.

set -o errexit
set -o nounset
set -o pipefail

if [[ $# -gt 0 ]]; then
  exec "$@"
fi

config_path=/opt/kafka/config/kafka.properties

# Read by this script or by Kafka's start scripts, so not written as properties
excluded=(
  KAFKA_CLUSTER_ID
  KAFKA_USER
  KAFKA_PASSWORD
  KAFKA_SCRAM_256_USERS
  KAFKA_SCRAM_256_PASSWORDS
  KAFKA_SCRAM_512_USERS
  KAFKA_SCRAM_512_PASSWORDS
  KAFKA_HEAP_OPTS
  KAFKA_JVM_PERFORMANCE_OPTS
  KAFKA_GC_LOG_OPTS
  KAFKA_JMX_OPTS
  KAFKA_LOG4J_OPTS
  KAFKA_OPTS
  KAFKA_DEBUG
)

defaults=(
  KAFKA_PROCESS_ROLES=broker,controller
  KAFKA_NODE_ID=0
  KAFKA_CONTROLLER_QUORUM_BOOTSTRAP_SERVERS=localhost:9093
  KAFKA_CONTROLLER_QUORUM_VOTERS=0@localhost:9093
  KAFKA_LISTENERS=PLAINTEXT://:9092,CONTROLLER://:9093
  KAFKA_ADVERTISED_LISTENERS=PLAINTEXT://localhost:9092,CONTROLLER://localhost:9093
  KAFKA_INTER_BROKER_LISTENER_NAME=PLAINTEXT
  KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER
  KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT,SSL:SSL,SASL_PLAINTEXT:SASL_PLAINTEXT,SASL_SSL:SASL_SSL
  KAFKA_NUM_NETWORK_THREADS=3
  KAFKA_NUM_IO_THREADS=8
  KAFKA_SOCKET_SEND_BUFFER_BYTES=102400
  KAFKA_SOCKET_RECEIVE_BUFFER_BYTES=102400
  KAFKA_SOCKET_REQUEST_MAX_BYTES=104857600
  KAFKA_LOG_DIRS=/var/log/kafka
  KAFKA_NUM_PARTITIONS=1
  KAFKA_NUM_RECOVERY_THREADS_PER_DATA_DIR=1
  KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1
  KAFKA_SHARE_COORDINATOR_STATE_TOPIC_REPLICATION_FACTOR=1
  KAFKA_SHARE_COORDINATOR_STATE_TOPIC_MIN_ISR=1
  KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1
  KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1
  KAFKA_LOG_RETENTION_HOURS=168
  KAFKA_LOG_SEGMENT_BYTES=1073741824
  KAFKA_LOG_RETENTION_CHECK_INTERVAL_MS=300000
)
for default in "${defaults[@]}"; do
  name=${default%%=*}
  if [[ -z "${!name:-}" ]]; then
    export "$default"
  fi
done

# KAFKA_FOO_BAR___BAZ__QUX -> foo.bar-baz_qux
to_property() {
  local key=${1#KAFKA_}
  key=${key//___/#DASH#}
  key=${key//__/#UNDERSCORE#}
  key=${key//_/.}
  key=${key//#UNDERSCORE#/_}
  key=${key//#DASH#/-}
  echo "${key,,}"
}

: > "$config_path"
for name in $(compgen -e | grep '^KAFKA_' | sort); do
  if [[ " ${excluded[*]} " == *" $name "* ]]; then
    continue
  fi
  echo "$(to_property "$name")=${!name}" >> "$config_path"
done

storage_args=(--cluster-id "${KAFKA_CLUSTER_ID:-4L6g3nShT-eMCtK--X86sw}" --config "$config_path" --ignore-formatted)
# KAFKA_SCRAM_256_USERS=alice,bob with KAFKA_SCRAM_256_PASSWORDS=a-pass,b-pass; likewise for 512
for algo in 256 512; do
  users_var=KAFKA_SCRAM_${algo}_USERS
  passwords_var=KAFKA_SCRAM_${algo}_PASSWORDS
  IFS=',' read -ra users <<< "${!users_var:-}"
  IFS=',' read -ra passwords <<< "${!passwords_var:-}"
  for i in "${!users[@]}"; do
    if [[ -n "${users[$i]}" && -n "${passwords[$i]:-}" ]]; then
      storage_args+=(--add-scram "SCRAM-SHA-${algo}=[name=${users[$i]},password=${passwords[$i]}]")
    fi
  done
done

# Each command uses its own class data sharing archive, built with the image
jvm_opts=${KAFKA_JVM_PERFORMANCE_OPTS:-}
echo "Formatting storage"
KAFKA_JVM_PERFORMANCE_OPTS="$jvm_opts -XX:SharedArchiveFile=/opt/kafka/storage.jsa" kafka-storage.sh format "${storage_args[@]}"

export KAFKA_JVM_PERFORMANCE_OPTS="$jvm_opts -XX:SharedArchiveFile=/opt/kafka/kafka.jsa"
echo "Starting Kafka"
exec kafka-server-start.sh "$config_path"
