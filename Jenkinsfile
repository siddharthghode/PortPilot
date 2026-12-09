pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
    }

    parameters {
        string(
            name: 'AWS_REGION',
            defaultValue: 'us-east-1',
            description: 'Target AWS region for ECR, S3, and EC2'
        )
        string(
            name: 'ECR_REPO_NAME',
            defaultValue: 'portpilot',
            description: 'Amazon ECR repository name'
        )
        string(
            name: 'EC2_KEY_NAME',
            defaultValue: 'portpilot-key',
            description: 'Existing AWS EC2 Key Pair name matching Jenkins SSH credentials'
        )
        string(
            name: 'ALLOWED_SSH_CIDR',
            defaultValue: '203.0.113.10/32',
            description: 'Trusted CIDR allowed to SSH (port 22) into EC2 (replace with Jenkins/operator /32)'
        )
        booleanParam(
            name: 'APPLY_TERRAFORM',
            defaultValue: false,
            description: 'Run Terraform apply to provision/update AWS VPC, ECR, S3, IAM, and EC2'
        )
        booleanParam(
            name: 'DEPLOY_TO_EC2',
            defaultValue: false,
            description: 'Deploy built ECR image to EC2 using Ansible (requires provisioned EC2 and SSH key)'
        )
        string(
            name: 'TARGET_EC2_IP',
            defaultValue: '',
            description: 'Optional EC2 public IP override when APPLY_TERRAFORM is false'
        )
    }

    environment {
        // Jenkins Credential IDs (configure in Manage Jenkins -> Credentials)
        AWS_CREDENTIALS_ID     = 'aws-credentials'
        EC2_SSH_CREDENTIALS_ID = 'ec2-ssh-key'

        TF_DIR      = "${env.WORKSPACE}/terraform"
        ANSIBLE_DIR = "${env.WORKSPACE}/ansible"
    }

    stages {
        stage('1. Checkout from GitHub') {
            steps {
                checkout scm
                script {
                    env.GIT_SHORT_SHA = sh(
                        script: 'git rev-parse --short HEAD',
                        returnStdout: true
                    ).trim()
                    env.IMAGE_TAG = "${env.GIT_SHORT_SHA ?: 'manual'}-${env.BUILD_NUMBER}"
                }
            }
        }

        stage('2. Dependency Installation') {
            steps {
                sh '''
                    set -euo pipefail
                    mkdir -p reports
                    python3 -m venv .venv
                    .venv/bin/pip install --upgrade pip setuptools wheel
                    .venv/bin/pip install -e ".[dev]"
                '''
            }
        }

        stage('3. Code Quality Checks') {
            steps {
                sh '''
                    set -euo pipefail
                    .venv/bin/ruff check portpilot tests
                    .venv/bin/ruff format --check portpilot tests
                    bash -n scripts/*.sh
                    if command -v terraform >/dev/null 2>&1; then
                        terraform -chdir="${TF_DIR}" fmt -check -recursive
                    fi
                '''
            }
        }

        stage('4. Unit Tests') {
            steps {
                sh '''
                    set -euo pipefail
                    .venv/bin/pytest -v --junitxml=reports/junit.xml
                    .venv/bin/python -m pip wheel --no-deps --wheel-dir dist .
                '''
            }
        }

        stage('5. Docker Image Build') {
            steps {
                sh '''
                    set -euo pipefail
                    docker build -t "portpilot:${IMAGE_TAG}" -t "portpilot:latest" .
                '''
            }
        }

        stage('6. Docker Image Validation') {
            steps {
                sh '''
                    set -euo pipefail
                    docker run --rm "portpilot:${IMAGE_TAG}" --version
                    docker run --rm --entrypoint /bin/sh "portpilot:${IMAGE_TAG}" -c \
                        'id -u && [ "$(id -u)" -ne 0 ]'
                    set +e
                    docker run --rm "portpilot:${IMAGE_TAG}" check --ports 80 --json > reports/container-smoke.json
                    rc=$?
                    set -e
                    if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
                        echo "Unexpected exit code from container check: $rc" >&2
                        exit "$rc"
                    fi
                    docker compose -f deployment/docker-compose.yml config >/dev/null
                '''
            }
        }

        stage('7. Authenticate with AWS ECR') {
            steps {
                withCredentials([[
                    $class: 'AmazonWebServicesCredentialsBinding',
                    credentialsId: env.AWS_CREDENTIALS_ID,
                    accessKeyVariable: 'AWS_ACCESS_KEY_ID',
                    secretKeyVariable: 'AWS_SECRET_ACCESS_KEY'
                ]]) {
                    script {
                        env.AWS_ACCOUNT_ID = sh(
                            script: 'aws sts get-caller-identity --query Account --output text',
                            returnStdout: true
                        ).trim()
                        env.ECR_REGISTRY = "${env.AWS_ACCOUNT_ID}.dkr.ecr.${params.AWS_REGION}.amazonaws.com"
                        env.ECR_IMAGE_URI = "${env.ECR_REGISTRY}/${params.ECR_REPO_NAME}"

                        sh '''
                            set +x
                            aws ecr get-login-password --region "${AWS_REGION}" \
                                | docker login --username AWS --password-stdin "${ECR_REGISTRY}"
                            set -x
                        '''
                    }
                }
            }
        }

        stage('8. Image Tagging') {
            steps {
                sh '''
                    set -euo pipefail
                    docker tag "portpilot:${IMAGE_TAG}" "${ECR_IMAGE_URI}:${IMAGE_TAG}"
                    docker tag "portpilot:${IMAGE_TAG}" "${ECR_IMAGE_URI}:latest"
                '''
            }
        }

        stage('9. Push Image to AWS ECR') {
            steps {
                withCredentials([[
                    $class: 'AmazonWebServicesCredentialsBinding',
                    credentialsId: env.AWS_CREDENTIALS_ID,
                    accessKeyVariable: 'AWS_ACCESS_KEY_ID',
                    secretKeyVariable: 'AWS_SECRET_ACCESS_KEY'
                ]]) {
                    sh '''
                        set -euo pipefail
                        aws ecr describe-repositories \
                            --repository-names "${ECR_REPO_NAME}" \
                            --region "${AWS_REGION}" >/dev/null 2>&1 || \
                        aws ecr create-repository \
                            --repository-name "${ECR_REPO_NAME}" \
                            --image-scanning-configuration scanOnPush=true \
                            --region "${AWS_REGION}" >/dev/null

                        docker push "${ECR_IMAGE_URI}:${IMAGE_TAG}"
                        docker push "${ECR_IMAGE_URI}:latest"
                    '''
                }
            }
        }

        stage('10. Deployment to EC2') {
            when {
                expression { return params.APPLY_TERRAFORM || params.DEPLOY_TO_EC2 }
            }
            steps {
                withCredentials([[
                    $class: 'AmazonWebServicesCredentialsBinding',
                    credentialsId: env.AWS_CREDENTIALS_ID,
                    accessKeyVariable: 'AWS_ACCESS_KEY_ID',
                    secretKeyVariable: 'AWS_SECRET_ACCESS_KEY'
                ]]) {
                    script {
                        if (params.APPLY_TERRAFORM) {
                            sh '''
                                set -euo pipefail
                                cd "${TF_DIR}"
                                terraform init -input=false
                                terraform validate
                                terraform plan -input=false \
                                    -var="aws_region=${AWS_REGION}" \
                                    -var="key_name=${EC2_KEY_NAME}" \
                                    -var="allowed_ssh_cidr=${ALLOWED_SSH_CIDR}" \
                                    -var="ecr_repository_name=${ECR_REPO_NAME}" \
                                    -out=tfplan
                                terraform apply -input=false -auto-approve tfplan
                            '''
                        }

                        env.EC2_PUBLIC_IP = params.TARGET_EC2_IP?.trim()
                        if (!env.EC2_PUBLIC_IP) {
                            env.EC2_PUBLIC_IP = sh(
                                script: 'terraform -chdir="${TF_DIR}" output -raw public_ip',
                                returnStdout: true
                            ).trim()
                        }
                        if (!env.EC2_PUBLIC_IP) {
                            error('EC2_PUBLIC_IP is empty. Set TARGET_EC2_IP or enable APPLY_TERRAFORM.')
                        }

                        env.S3_BACKUP_BUCKET = sh(
                            script: 'terraform -chdir="${TF_DIR}" output -raw s3_backup_bucket 2>/dev/null || true',
                            returnStdout: true
                        ).trim()

                        writeFile(
                            file: "${env.ANSIBLE_DIR}/inventory.ini",
                            text: "[portpilot_servers]\n${env.EC2_PUBLIC_IP} ansible_user=ubuntu\n"
                        )
                    }

                    sshagent(credentials: [env.EC2_SSH_CREDENTIALS_ID]) {
                        sh '''
                            set -euo pipefail
                            export AWS_REGION="${AWS_REGION}"
                            export ECR_REGISTRY="${ECR_REGISTRY}"
                            export PORTPILOT_IMAGE="${ECR_IMAGE_URI}"
                            export PORTPILOT_TAG="${IMAGE_TAG}"
                            export S3_BACKUP_BUCKET="${S3_BACKUP_BUCKET}"
                            cd "${ANSIBLE_DIR}"
                            ansible-playbook -i inventory.ini playbooks/setup-server.yml
                            ansible-playbook -i inventory.ini playbooks/deploy-app.yml
                        '''
                    }
                }
            }
        }

        stage('11. Application Health Check') {
            when {
                expression { return (params.APPLY_TERRAFORM || params.DEPLOY_TO_EC2) && env.EC2_PUBLIC_IP }
            }
            steps {
                sshagent(credentials: [env.EC2_SSH_CREDENTIALS_ID]) {
                    sh '''
                        set -euo pipefail
                        curl -fsS --retry 5 --retry-delay 5 "http://${EC2_PUBLIC_IP}/healthz"
                        curl -fsS "http://${EC2_PUBLIC_IP}/" | head -c 500
                        ssh -o StrictHostKeyChecking=no "ubuntu@${EC2_PUBLIC_IP}" \
                            "cd /opt/portpilot && docker compose run --rm portpilot --version"
                    '''
                }
            }
        }

        stage('12. Deployment Result Reporting') {
            steps {
                script {
                    echo "=== Pipeline Summary ==="
                    echo "Git SHA      : ${env.GIT_SHORT_SHA ?: 'N/A'}"
                    echo "Image URI    : ${env.ECR_IMAGE_URI ?: 'portpilot'}:${env.IMAGE_TAG ?: 'latest'}"
                    echo "EC2 Host     : ${env.EC2_PUBLIC_IP ?: 'Not deployed (build/push only)'}"
                    echo "Rollback Cmd : ROLLBACK_TAG=<previous_tag> ansible-playbook -i ansible/inventory.ini ansible/playbooks/rollback.yml"
                }
            }
        }
    }

    post {
        always {
            archiveArtifacts artifacts: 'reports/*.xml,reports/*.json', allowEmptyArchive: true
            sh '''
                if [ -n "${ECR_REGISTRY:-}" ]; then
                    docker logout "${ECR_REGISTRY}" || true
                fi
                rm -f "${TF_DIR}/tfplan" "${ANSIBLE_DIR}/inventory.ini"
            '''
        }
        success {
            echo "Pipeline succeeded. Image: ${env.ECR_IMAGE_URI ?: 'portpilot'}:${env.IMAGE_TAG ?: 'latest'}"
        }
        failure {
            echo "Pipeline failed. Review logs above. For EC2 rollback run: ROLLBACK_TAG=<previous_tag> ansible-playbook -i ansible/inventory.ini ansible/playbooks/rollback.yml"
        }
    }
}
